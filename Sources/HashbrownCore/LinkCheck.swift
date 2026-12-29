import Foundation

/// A link or image in a document, and the top-level block it's in.
public struct DocumentLink: Equatable, Sendable {
    public var text: String
    public var target: String
    public var block: Int
    public var image: Bool
    /// Set by Check Links: the note the link is in, nil for the page being checked, and which of its links it is.
    var source: URL?
    var place = 0
}

/// A link that doesn't lead anywhere.
public struct LinkIssue: Equatable, Sendable {
    public var link: DocumentLink
    public var problem: String
}

public enum LinkCheck {
    /// Every link and image, in reading order.
    public static func links(in document: MDDocument) -> [DocumentLink] {
        var found: [DocumentLink] = []
        func visit(_ inlines: [MDInline], _ block: Int) {
            for (index, inline) in inlines.enumerated() {
                switch inline {
                case .html(let raw):
                    // An HTML link or picture in a sentence. The link's text is what follows, to its closing tag.
                    guard let tag = InlineTag(raw), !tag.closing else { break }
                    if tag.name == "a", let target = tag.attributes["href"] {
                        let text = inlines[(index + 1)...].prefix { $0 != .html("</a>") }
                        found.append(DocumentLink(text: Array(text).plain, target: target, block: block, image: false))
                    } else if tag.name == "img", let source = tag.attributes["src"] {
                        found.append(DocumentLink(text: tag.attributes["alt"] ?? "", target: source, block: block, image: true))
                    }
                case .link(let text, let url), .reference(let text, _, let url, _):
                    found.append(DocumentLink(text: text.plain, target: url, block: block, image: false))
                    visit(text, block)
                case .wiki(let wiki):
                    found.append(DocumentLink(text: wiki.words, target: wiki.source, block: block, image: false))
                case .image(let alt, let url):
                    found.append(DocumentLink(text: alt, target: url, block: block, image: true))
                case .emphasis(let inner), .strong(let inner), .strike(let inner):
                    visit(inner, block)
                default:
                    break
                }
            }
        }
        func visit(_ block: MDBlock, _ index: Int) {
            switch block {
            case .heading(_, _, let inlines), .paragraph(_, let inlines):
                visit(inlines, index)
            case .list(_, _, _, let items):
                for item in items {
                    visit(item.inlines, index)
                    item.children.forEach { visit($0, index) }
                }
            case .quote(_, let blocks), .callout(_, _, _, let blocks):
                blocks.forEach { visit($0, index) }
            case .table(_, _, let header, let rows):
                (([header] + rows).joined()).forEach { visit($0.inlines, index) }
            case .image(_, let alt, let url):
                found.append(DocumentLink(text: alt, target: url, block: index, image: true))
            case .html(_, let source):
                for link in HTMLContent.links(HTMLContent.flow(source)) {
                    found.append(DocumentLink(text: link.text, target: link.target, block: index, image: link.image))
                }
            case .code, .math, .rule:
                break
            }
        }
        for (index, block) in document.blocks.enumerated() { visit(block, index) }
        return found
    }

    /// A heading's anchor, by GitHub's rule: lowercase, punctuation dropped, spaces to hyphens.
    public static func slug(_ heading: String) -> String {
        heading.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" || $0 == "_" }
            .replacingOccurrences(of: " ", with: "-")
    }

    /// The anchors a document's headings answer to. A repeated heading also gets `-1`, `-2`, as on GitHub.
    public static func anchors(in document: MDDocument) -> Set<String> {
        Set(HeadingOutline.targets(in: document, includingNested: true).map(\.heading.anchor))
    }

    /// A link to a line, as coding agents write them: `notes.md:120` (`notes.md:120:5` names a column too),
    /// GitHub's `notes.md#L120` (and `#L120-L130`, which starts at 120), or `#L120` on this page. The path, empty
    /// for this page, and the line. Nil for anything else, a web address with a port included.
    public static func lineTarget(_ target: String) -> (path: String, line: Int)? {
        let target = target.trimmingCharacters(in: .whitespaces)
        if let hash = target.lastIndex(of: "#") {
            let fragment = target[target.index(after: hash)...]
            guard fragment.hasPrefix("L") else { return nil }
            let digits = fragment.dropFirst().prefix(while: \.isASCIIDigit)
            let rest = fragment.dropFirst(1 + digits.count)
            guard let line = Int(digits), line > 0,
                  rest.isEmpty || (rest.hasPrefix("-L") && rest.count > 2 && rest.dropFirst(2).allSatisfy(\.isASCIIDigit)) else { return nil }
            return (String(target[..<hash]), line)
        }
        guard !target.contains("://") else { return nil }
        let parts = target.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3, parts.dropFirst().allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCIIDigit) }),
              let line = Int(parts[1]), line > 0, !(String(parts[0]) as NSString).pathExtension.isEmpty else { return nil }
        return (String(parts[0]), line)
    }

    public static func isWeb(_ target: String) -> Bool {
        let lower = target.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://")
    }

    /// The file a relative link points at, and its `#section` if it names one. Nil for web, mail and other
    /// schemes, and for a link to a section of this document.
    public static func file(for target: String, base: URL?) -> (url: URL, anchor: String?)? {
        guard let base, !target.isEmpty, !target.hasPrefix("#"), !target.hasPrefix("//") else { return nil }
        if let scheme = URL(string: target)?.scheme, scheme.count > 1 { return nil }
        if target.contains("@"), !target.contains("/") { return nil }
        let parts = target.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let path = String(parts[0]).removingPercentEncoding ?? String(parts[0])
        guard !path.isEmpty else { return nil }
        let expanded = path.hasPrefix("~") ? (path as NSString).expandingTildeInPath : path
        // Appended, not resolved against the folder: a folder's URL without its final slash would lose its last part.
        let url = (expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : base.appendingPathComponent(expanded)).standardizedFileURL
        return (url, parts.count > 1 ? String(parts[1]) : nil)
    }

    /// The file a link names, there or not. Nil for a web address, a place on this page, and a note's name that
    /// no file or several have.
    static func destination(of target: String, base: URL?, wikiFiles: WikiFiles?) -> URL? {
        if let wiki = WikiLink(target) {
            let matches = wikiFiles?.matches(wiki, beside: base) ?? []
            return matches.count == 1 ? matches[0] : nil
        }
        return file(for: lineTarget(target)?.path ?? target.trimmingCharacters(in: .whitespaces), base: base)?.url
    }

    /// What's wrong with a link to a file or a section, or nil if it leads somewhere. Web links aren't touched:
    /// `checkWeb` asks their servers. `own` is this document's anchors, and `others` remembers other files', by their real paths.
    public static func problem(with target: String, base: URL?, own: Set<String>, others: inout [String: Set<String>], wikiFiles: WikiFiles? = nil) -> String? {
        if let wiki = WikiLink(target) {
            if wiki.page.isEmpty, let heading = wiki.heading {
                return own.contains(slug(heading)) ? nil : "No heading “\(heading)” on this page"
            }
            let files = wikiFiles ?? WikiFiles(base.map(WikiFiles.beside) ?? [])
            let matches = files.matches(wiki, beside: base)
            guard let file = matches.first else { return "No note named “\(wiki.page)”" }
            guard matches.count == 1 else { return "Several notes match “\(wiki.page)”. Include a folder name." }
            return headingProblem(wiki.heading, in: file, others: &others)
        }
        let target = target.trimmingCharacters(in: .whitespaces)
        if target.isEmpty { return "The link has no destination" }
        // A line of a file must be there; a line of this page isn't counted here.
        if let lined = lineTarget(target) {
            guard !lined.path.isEmpty, let file = file(for: lined.path, base: base) else { return nil }
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: file.url.path, isDirectory: &isFolder), !isFolder.boolValue else { return "No file at \(file.url.path)" }
            let text = (try? Data(contentsOf: file.url)).map(FilePrep.decode) ?? ""
            let count = text.split(separator: "\n", omittingEmptySubsequences: false).count - (text.hasSuffix("\n") ? 1 : 0)
            return lined.line <= count ? nil : "No line \(lined.line) in \(file.url.lastPathComponent), which has \(count)"
        }
        if target.hasPrefix("#") {
            let anchor = String(target.dropFirst())
            let wanted = slug(anchor.removingPercentEncoding ?? anchor)
            return wanted.isEmpty || own.contains(wanted) ? nil : "No heading “\(anchor)” on this page"
        }
        guard let file = file(for: target, base: base) else { return nil }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.url.path, isDirectory: &isFolder) else { return "No file at \(file.url.path)" }
        guard let anchor = file.anchor, !anchor.isEmpty, !isFolder.boolValue, FilePrep.detect(filename: file.url.lastPathComponent).isMarkdown else { return nil }
        return headingProblem(anchor, in: file.url, others: &others)
    }

    private static func headingProblem(_ heading: String?, in file: URL, others: inout [String: Set<String>]) -> String? {
        guard let heading else { return nil }
        let path = FolderScan.real(file)
        if others[path] == nil {
            others[path] = (try? Data(contentsOf: file)).map { anchors(in: MDDocument.parse(FilePrep.decode($0))) } ?? []
        }
        return others[path]!.contains(slug(heading.removingPercentEncoding ?? heading)) ? nil : "No heading “\(heading)” in \(file.lastPathComponent)"
    }

    /// Links to files that aren't there and to sections that don't exist, here or in another Markdown file.
    public static func localIssues(in document: MDDocument, base: URL?, wikiFiles: WikiFiles? = nil) -> [LinkIssue] {
        let own = anchors(in: document)
        var others: [String: Set<String>] = [:]
        var files = wikiFiles
        return links(in: document).compactMap { link in
            if files == nil, link.target.hasPrefix("[["), let base { files = WikiFiles(WikiFiles.beside(base)) }
            return problem(with: link.target, base: base, own: own, others: &others, wikiFiles: files).map { LinkIssue(link: link, problem: $0) }
        }
    }

    /// Asks each web link's server whether the page is there, a few at a time. A server that refuses the short
    /// question (HEAD) is asked the long way; one that answers 401, 403 or 429 is there, just not for us.
    public static func checkWeb(_ links: [DocumentLink]) async -> [LinkIssue] {
        let targets = Array(Set(links.filter { isWeb($0.target) }.map(\.target)))
        var problems: [String: String] = [:]
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        let session = URLSession(configuration: config)
        await withTaskGroup(of: (String, String?).self) { group in
            var waiting = targets[...]
            func add() {
                guard let target = waiting.popFirst() else { return }
                group.addTask { (target, await problem(with: target, session: session)) }
            }
            for _ in 0..<6 { add() }
            for await (target, problem) in group {
                if let problem { problems[target] = problem }
                add()
            }
        }
        return links.compactMap { link in problems[link.target].map { LinkIssue(link: link, problem: $0) } }
    }

    private static func problem(with target: String, session: URLSession) async -> String? {
        guard let url = URL(string: target), url.host != nil else { return "Not a web address" }
        for method in ["HEAD", "GET"] {
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("Mozilla/5.0 (Macintosh) Hashbrown link check", forHTTPHeaderField: "User-Agent")
            do {
                let (_, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if (200..<400).contains(status) || [401, 403, 429].contains(status) { return nil }
                if method == "GET" { return "The server answered \(status)" }
            } catch {
                if method == "GET" { return (error as? URLError)?.localizedDescription ?? "The server didn’t answer" }
            }
        }
        return nil
    }
}

private extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
