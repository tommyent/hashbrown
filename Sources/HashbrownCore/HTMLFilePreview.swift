import Foundation

/// An HTML file's inert preview. The source is kept separately and is never rewritten with this HTML.
public enum HTMLFilePreview {
    /// Left out of the preview. A button is kept as an inert box and inline SVG is drawn through `SafeSVG`.
    private static let omitted: Set<String> = [
        "script", "iframe", "fencedframe", "frame", "frameset", "object", "embed", "applet", "form", "input",
        "select", "option", "optgroup", "textarea", "video", "audio", "canvas", "math", "template",
        "link", "meta", "base", "noscript", "portal"
    ]
    /// What the bar's note calls each left-out thing a reader would have seen or run. Head material isn't counted.
    private static let hiddenKinds: [String: String] = [
        "script": "script", "canvas": "canvas", "form": "form", "input": "form field", "select": "form field", "textarea": "form field",
        "iframe": "frame", "fencedframe": "frame", "frame": "frame", "frameset": "frame", "portal": "frame",
        "object": "embedded object", "embed": "embedded object", "applet": "embedded object",
        "video": "video", "audio": "audio clip", "math": "formula"
    ]
    /// The HTML parser lowercases names; SVG's own keep their case.
    private static let svgNames = ["viewbox": "viewBox", "preserveaspectratio": "preserveAspectRatio"]
    private static let attributes: Set<String> = [
        "id", "class", "style", "title", "alt", "width", "height", "align", "valign", "colspan", "rowspan",
        "role", "dir", "lang", "scope", "span", "start", "type", "value", "open", "loading"
    ]
    private static let voids = HTMLParser.voidTags
    private static let maxAssetBytes = 8 * 1024 * 1024
    private static let inlineImageTypes: Set<String> = [
        "data:image/png;base64", "data:image/jpeg;base64", "data:image/gif;base64", "data:image/webp;base64"
    ]
    private static let linkedExtensions: Set<String> = [
        "html", "htm", "md", "txt", "json", "png", "jpg", "jpeg", "gif", "webp", "heic", "tif", "tiff", "bmp"
    ]
    private static let cssURLs = try! NSRegularExpression(pattern: #"url\(\s*(['"]?)(.*?)\1\s*\)"#, options: [.caseInsensitive, .dotMatchesLineSeparators])

    /// Whether a script-free preview has anything a reader can see. CSS-generated content is not counted.
    public static func hasVisibleContent(_ source: String) -> Bool {
        func visible(_ node: HTMLNode) -> Bool {
            switch node {
            case .text(let text): return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case .element(let name, _, let children):
                if omitted.contains(name) || ["head", "style", "title"].contains(name) { return false }
                if ["img", "hr", "table", "svg"].contains(name) { return true }
                return children.contains(where: visible)
            }
        }
        return HTMLParser.parse(source).contains(where: visible)
    }

    /// What the preview leaves out that a reader would have seen or run, by kind in the order met, each counted once
    /// however much is inside it.
    public static func hidden(_ source: String) -> [(kind: String, count: Int)] {
        var counts: [(kind: String, count: Int)] = []
        func walk(_ node: HTMLNode) {
            guard case .element(let name, _, let children) = node else { return }
            guard let kind = hiddenKinds[name] else { return children.forEach(walk) }
            if let at = counts.firstIndex(where: { $0.kind == kind }) { counts[at].count += 1 } else { counts.append((kind, 1)) }
        }
        HTMLParser.parse(source).forEach(walk)
        return counts
    }

    /// "3 items hidden: 2 scripts, a canvas", or nil when nothing is.
    public static func hiddenNote(_ hidden: [(kind: String, count: Int)]) -> String? {
        let total = hidden.reduce(0) { $0 + $1.count }
        guard total > 0 else { return nil }
        let parts = hidden.map { kind, count in
            count == 1 ? ("aeiou".contains(kind.first ?? "x") ? "an " : "a ") + kind : "\(count) \(kind)\(kind.hasSuffix("s") ? "es" : "s")"
        }
        return "\(total) \(total == 1 ? "item" : "items") hidden: " + parts.joined(separator: ", ")
    }

    public static func blankPreviewExplanation(_ source: String) -> String {
        let drawingTags: Set<String> = ["canvas", "video", "audio", "iframe", "fencedframe", "frame", "frameset", "object", "embed", "applet", "form", "input", "select", "textarea", "math", "template", "portal"]
        var script = false
        var omittedDrawing = false
        func inspect(_ node: HTMLNode) {
            guard case .element(let name, _, let children) = node else { return }
            if name == "script" { script = true }
            if drawingTags.contains(name) { omittedDrawing = true }
            children.forEach(inspect)
        }
        HTMLParser.parse(source).forEach(inspect)
        if script { return "This page may draw its content with scripts, which Hashbrown blocks." }
        if omittedDrawing { return "This page contains visual elements that the preview omits." }
        return "The HTML has no visible content in this preview."
    }

    public static func make(_ source: String, beside file: URL?) -> String {
        let resolved = file.flatMap { realpath($0.deletingLastPathComponent().path, nil) }
        defer { free(resolved) }
        let folder = resolved.map { URL(fileURLWithPath: String(cString: $0), isDirectory: true) }
        let body = HTMLParser.parse(source).map { render($0, folder: folder) }.joined()
        return """
        <!doctype html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none'; form-action 'none'; base-uri 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:">\(body)
        """
    }

    private static func render(_ node: HTMLNode, folder: URL?) -> String {
        switch node {
        case .text(let value): return escape(value)
        case .element(let name, let values, let children):
            guard !omitted.contains(name) else { return "" }
            // Inline SVG: its geometry and words only, as a same-folder SVG picture is.
            if name == "svg" { return SafeSVG.make(Data(xml(node).utf8)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
            var attrs = values.keys.sorted().compactMap { key -> String? in
                guard let value = values[key], !(name == "button" && key == "type") else { return nil }
                let kept: String?
                switch key {
                case "href" where name == "a": kept = link(value, folder: folder)
                case "src" where name == "img": kept = asset(value, folder: folder)
                case "style": kept = css(value, folder: folder)
                default: kept = attributes.contains(key) || key.hasPrefix("aria-") ? value : nil
                }
                return kept.map { " \(key)=\"\(escape($0))\"" }
            }.joined()
            // A button is a box with its label: nothing runs, so it does nothing, and it neither submits nor takes focus.
            if name == "button" { attrs += #" type="button" tabindex="-1""# }
            if voids.contains(name) { return "<\(name)\(attrs)>" }
            let contents = name == "style" ? css(children.compactMap { if case .text(let text) = $0 { return text }; return nil }.joined(), folder: folder)
                : children.map { render($0, folder: folder) }.joined()
            return "<\(name)\(attrs)>\(contents)</\(name)>"
        }
    }

    /// An element written back as XML, for `SafeSVG` to read.
    private static func xml(_ node: HTMLNode) -> String {
        switch node {
        case .text(let value): return escape(value)
        case .element(let name, let values, let children):
            let attrs = values.keys.sorted().map { " \(svgNames[$0] ?? $0)=\"\(escape(values[$0] ?? ""))\"" }.joined()
            return "<\(name)\(attrs)>" + children.map(xml).joined() + "</\(name)>"
        }
    }

    private static func link(_ value: String, folder: URL?) -> String? {
        if value.hasPrefix("#") { return value }
        guard let url = URL(string: value) else { return nil }
        if let scheme = url.scheme?.lowercased() {
            return ["http", "https", "mailto"].contains(scheme) ? value : nil
        }
        guard let local = localURL(value, folder: folder) else { return nil }
        return local.absoluteString
    }

    static func asset(_ value: String, folder: URL?) -> String? {
        if value.lowercased().hasPrefix("data:") { return inlineImage(value) }
        guard let (data, ext) = localAsset(value, folder: folder) else { return nil }
        let mime: String
        switch ext {
        case "png": mime = "image/png"
        case "jpg", "jpeg": mime = "image/jpeg"
        case "gif": mime = "image/gif"
        case "webp": mime = "image/webp"
        case "svg":
            guard let safe = SafeSVG.make(data) else { return nil }
            return "data:image/svg+xml;base64,\(safe.base64EncodedString())"
        case "woff": mime = "font/woff"
        case "woff2": mime = "font/woff2"
        default: return nil
        }
        return "data:\(mime);base64,\(data.base64EncodedString())"
    }

    static func inlineImage(_ value: String) -> String? {
        guard let comma = value.firstIndex(of: ","),
              inlineImageTypes.contains(String(value[..<comma]).lowercased()) else { return nil }
        let encoded = String(value[value.index(after: comma)...])
        guard encoded.utf8.count <= ((maxAssetBytes + 2) / 3) * 4,
              let data = Data(base64Encoded: encoded), data.count <= maxAssetBytes else { return nil }
        return value
    }

    private static func localAsset(_ value: String, folder: URL?) -> (Data, String)? {
        guard let folder, !value.hasPrefix("/"), !value.hasPrefix("\\"),
              let url = URLComponents(string: value), url.scheme == nil, url.host == nil else { return nil }
        let path = url.path.removingPercentEncoding ?? url.path
        guard !path.utf8.contains(0) else { return nil }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != ".." }) else { return nil }
        let components = parts.filter { $0 != "." }
        guard !components.isEmpty else { return nil }
        var folderFD = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard folderFD >= 0 else { return nil }
        defer { close(folderFD) }
        for part in components.dropLast() {
            let next = openat(folderFD, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard next >= 0 else { return nil }
            close(folderFD)
            folderFD = next
        }
        guard let last = components.last else { return nil }
        let fileFD = openat(folderFD, String(last), O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fileFD >= 0 else { return nil }
        defer { close(fileFD) }
        var info = stat()
        guard fstat(fileFD, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size >= 0, info.st_size <= maxAssetBytes,
              let data = try? FileHandle(fileDescriptor: fileFD, closeOnDealloc: false).readToEnd() else { return nil }
        return (data, String(last).split(separator: ".").last.map(String.init)?.lowercased() ?? "")
    }

    private static func localURL(_ value: String, folder: URL?) -> URL? {
        guard let folder, !value.hasPrefix("/"), !value.hasPrefix("\\"), !value.hasPrefix("//"),
              let parts = URLComponents(string: value), parts.scheme == nil, parts.host == nil else { return nil }
        let path = parts.path.removingPercentEncoding ?? parts.path
        guard !path.isEmpty else { return nil }
        let local = folder.appendingPathComponent(path).standardizedFileURL
        return safeLocalLink(local, inside: folder)
    }

    /// The same gate is used when making a link and when opening one after a click.
    public static func safeLocalLink(_ url: URL, inside folder: URL) -> URL? {
        guard url.isFileURL,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isAliasFileKey]),
              values.isRegularFile == true, values.isAliasFile == false,
              let root = realpath(folder.path, nil) else { return nil }
        defer { free(root) }
        guard let resolved = realpath(url.path, nil) else { return nil }
        defer { free(resolved) }
        let address = String(cString: resolved)
        guard address.hasPrefix(String(cString: root) + "/") else { return nil }
        let target = URL(fileURLWithPath: address)
        guard linkedExtensions.contains(target.pathExtension.lowercased()) else { return nil }
        var info = stat()
        guard stat(address, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o111 == 0 else { return nil }
        return target
    }

    private static func css(_ value: String, folder: URL?) -> String {
        let lower = value.lowercased()
        // Escaped CSS names and image-set can hide remote URLs from a literal url() rewrite.
        guard !value.contains("\\"), !lower.contains("@import"), !lower.contains("image-set("),
              !lower.contains("image(") else { return "" }
        let text = value as NSString
        var result = value
        for match in cssURLs.matches(in: value, range: NSRange(location: 0, length: text.length)).reversed() {
            let raw = text.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            let replacement = asset(raw, folder: folder) ?? ""
            if let range = Range(match.range, in: result) { result.replaceSubrange(range, with: "url(\"\(replacement)\")") }
        }
        return result.replacingOccurrences(of: "</style", with: "<\\/style", options: .caseInsensitive)
    }

    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
