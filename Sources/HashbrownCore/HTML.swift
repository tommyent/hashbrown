import Foundation

/// Whether a line opens a block of raw HTML, and what ends the block: CommonMark's seven start conditions.
///
/// One departure from CommonMark. Its seventh condition wants the opening tag alone on its line, and calls
/// `<a href="…"><img …></a>` a paragraph with HTML inside it. Here a line that opens with any tag starts a
/// block, whatever follows the tag: a block is drawn whole, with its pictures at their sizes side by side,
/// where a tag inside a sentence (`MDInline.html`) only styles the words around it. Like CommonMark's, such
/// a block can't cut into a paragraph, and its text is still read as Markdown (`markdownInside`).
struct HTMLBlockStart {
    /// What the line opens with, lowercased, to look for `closing` after it.
    let opening: String
    /// What closes the block, lowercased. Nil when a blank line does.
    let closing: String?
    /// Conditions 1 to 6 can start in the middle of a paragraph; the seventh can't.
    let interruptsParagraph: Bool
    /// The block opened with a tag that sits inside text (`<a>`, `<img>`, `<b>`), not one that makes a block.
    let markdownInside: Bool

    /// Elements whose opening or closing tag starts a block that ends at a blank line (condition 6).
    static let blockTags: Set<String> = [
        "address", "article", "aside", "base", "basefont", "blockquote", "body", "caption", "center", "col",
        "colgroup", "dd", "details", "dialog", "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure",
        "footer", "form", "frame", "frameset", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header", "hr",
        "html", "iframe", "legend", "li", "link", "main", "menu", "menuitem", "nav", "noframes", "ol",
        "optgroup", "option", "p", "param", "search", "section", "summary", "table", "tbody", "td", "tfoot",
        "th", "thead", "title", "tr", "track", "ul"
    ]
    /// Elements that hold text as it is, to their closing tag, blank lines included (condition 1).
    static let rawTags: Set<String> = ["script", "pre", "style", "textarea"]

    init?(line: String) {
        let indent = line.prefix { $0 == " " }.count
        guard indent < 4 else { return nil }
        if MarkdownComments.isCommentMarkerStart(line) { return nil }
        let text = line.dropFirst(indent).lowercased()
        guard text.hasPrefix("<") else { return nil }
        for (open, close) in [("<!--", "-->"), ("<?", "?>"), ("<![cdata[", "]]>")] where text.hasPrefix(open) {
            self.init(opening: open, closing: close, interruptsParagraph: true, markdownInside: false)
            return
        }
        if text.hasPrefix("<!"), text.dropFirst(2).first?.isLetter == true {
            self.init(opening: "<!", closing: ">", interruptsParagraph: true, markdownInside: false)
            return
        }
        var rest = text.dropFirst()
        let closingTag = rest.first == "/"
        if closingTag { rest = rest.dropFirst() }
        let name = String(rest.prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
        guard let first = name.first, first.isLetter else { return nil }
        // What follows the name tells a tag from an address in angle brackets, `<https://…>`.
        let after = rest.dropFirst(name.count)
        guard after.isEmpty || after.first == " " || after.first == "\t" || after.first == ">" || after.hasPrefix("/>") else { return nil }
        if Self.rawTags.contains(name) {
            guard !closingTag else { return nil }
            self.init(opening: "<" + name, closing: "</\(name)>", interruptsParagraph: true, markdownInside: false)
        } else {
            let block = Self.blockTags.contains(name)
            self.init(opening: "<" + name, closing: nil, interruptsParagraph: block, markdownInside: !block)
        }
    }

    private init(opening: String, closing: String?, interruptsParagraph: Bool, markdownInside: Bool) {
        self.opening = opening
        self.closing = closing
        self.interruptsParagraph = interruptsParagraph
        self.markdownInside = markdownInside
    }
}

// MARK: Reading HTML

/// One piece of HTML: text, or an element with its attributes and what's inside it.
public indirect enum HTMLNode: Equatable, Sendable {
    case text(String)
    case element(name: String, attributes: [String: String], children: [HTMLNode])
}

/// Reads HTML the forgiving way browsers do: a tag left open closes where its parent does, a closing tag
/// with nothing to close is ignored, and a `<` that starts no tag is text. Comments are dropped.
public enum HTMLParser {
    static let voidTags: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"]
    /// Their content is text to the closing tag, whatever it looks like.
    static let textTags: Set<String> = ["script", "style", "textarea", "title", "xmp", "iframe", "noembed", "noframes"]

    public static func parse(_ source: String) -> [HTMLNode] {
        var reader = Reader(text: Array(source))
        return reader.read()
    }

    /// How deep elements nest. A tag opened deeper than this is left out of the tree and what's inside it joins
    /// its parent, so everything that walks the tree (and the tree's own release) stays well inside a small
    /// thread's stack: a thousand nested `<div>`s used to end the process. READMEs nest about eight deep.
    static let maxDepth = 32

    private struct Reader {
        let text: [Character]
        var at = 0
        /// Every tag that's open, in order. One opened past the depth limit is `skipped`: it's kept here, so
        /// that its own close ends it and not some tag of the same name further out, but it's no element of
        /// the tree and holds no children.
        var open: [(name: String, attributes: [String: String], children: [HTMLNode], skipped: Bool)] = [("", [:], [], false)]
        /// Where in `open` the elements of the tree are; the last is the one that takes what's read next.
        var tree = [0]
        /// How many of the tree's open elements are left out with all they hold (svg, noscript, a form).
        var leftOut = 0
        var pending = ""
        /// Where a tag that never ends has been found to lead nowhere, so the `<`s after it don't each read
        /// to the end of the text again: places between attributes, and the first quote of each kind that
        /// is never closed. Without them 20,000 unclosed `<img src="` took over two minutes.
        var dead = Set<Int>()
        var unclosed: [Character: Int] = [:]
        var lastClose = -1

        mutating func read() -> [HTMLNode] {
            lastClose = text.lastIndex(of: ">") ?? -1
            while at < text.count {
                if text[at] == "<", tag() { continue }
                pending.append(text[at])
                at += 1
            }
            flush()
            while open.count > 1 { close() }
            return open[0].children
        }

        private mutating func add(_ node: HTMLNode) {
            open[tree[tree.count - 1]].children.append(node)
        }

        private mutating func flush() {
            guard !pending.isEmpty else { return }
            add(.text(HTMLEntities.decode(pending)))
            pending = ""
        }

        private mutating func close() {
            let done = open.removeLast()
            guard !done.skipped else { return }
            tree.removeLast()
            if HTMLSafe.dropped.contains(done.name) { leftOut -= 1 }
            add(.element(name: done.name, attributes: done.attributes, children: done.children))
        }

        private func has(_ prefix: String, at index: Int) -> Bool {
            let wanted = Array(prefix)
            guard index + wanted.count <= text.count else { return false }
            return zip(wanted, text[index...]).allSatisfy { String($0) == $1.lowercased() }
        }

        private func find(_ marker: String, from index: Int) -> Int? {
            var i = index
            while i < text.count {
                if has(marker, at: i) { return i }
                i += 1
            }
            return nil
        }

        /// Reads the tag at `at`, if there is one, and moves past it.
        private mutating func tag() -> Bool {
            if has("<!--", at: at) {
                flush()
                at = find("-->", from: at + 4).map { $0 + 3 } ?? text.count
                return true
            }
            // Every other tag ends in a `>`.
            guard at < lastClose else { return false }
            if has("<!", at: at) || has("<?", at: at) {
                guard let end = find(">", from: at) else { return false }
                flush()
                at = end + 1
                return true
            }
            var i = at + 1
            let closing = i < text.count && text[i] == "/"
            if closing { i += 1 }
            var name = ""
            while i < text.count, text[i].isASCII, text[i].isLetter || text[i].isNumber || text[i] == "-" {
                name.append(contentsOf: text[i].lowercased())
                i += 1
            }
            guard let first = name.first, first.isLetter else { return false }
            var attributes: [String: String] = [:]
            var selfClosing = false
            var visited: [Int] = []
            func fail() -> Bool {
                dead.formUnion(visited)
                return false
            }
            while true {
                while i < text.count, text[i].isWhitespace { i += 1 }
                guard i < text.count, !dead.contains(i) else { return fail() }
                visited.append(i)
                if text[i] == ">" { i += 1; break }
                if text[i] == "/" {
                    selfClosing = true
                    i += 1
                    continue
                }
                var key = ""
                while i < text.count, !text[i].isWhitespace, text[i] != "=", text[i] != ">", text[i] != "/" {
                    key.append(contentsOf: text[i].lowercased())
                    i += 1
                }
                while i < text.count, text[i].isWhitespace { i += 1 }
                var value = ""
                if i < text.count, text[i] == "=" {
                    i += 1
                    while i < text.count, text[i].isWhitespace { i += 1 }
                    if i < text.count, text[i] == "\"" || text[i] == "'" {
                        let quote = text[i]
                        if let from = unclosed[quote], i >= from { return fail() }
                        let opened = i
                        i += 1
                        while i < text.count, text[i] != quote { value.append(text[i]); i += 1 }
                        guard i < text.count else {
                            unclosed[quote] = opened
                            return fail()
                        }
                        i += 1
                    } else {
                        while i < text.count, !text[i].isWhitespace, text[i] != ">" { value.append(text[i]); i += 1 }
                    }
                }
                if !key.isEmpty, attributes[key] == nil { attributes[key] = HTMLEntities.decode(value) }
            }
            flush()
            at = i
            if closing {
                // Closes the nearest one open; whatever was opened inside it and left open closes with it.
                if let match = open.lastIndex(where: { $0.name == name }), match > 0 {
                    while open.count > match { close() }
                }
                return true
            }
            closeSiblings(of: name)
            if HTMLParser.voidTags.contains(name) || selfClosing {
                add(.element(name: name, attributes: attributes, children: []))
            } else if HTMLParser.textTags.contains(name) {
                let end = find("</" + name, from: at) ?? text.count
                let inside = String(text[at..<end])
                add(.element(name: name, attributes: attributes, children: inside.isEmpty ? [] : [.text(inside)]))
                at = find(">", from: end).map { $0 + 1 } ?? text.count
            } else {
                // Past the depth limit a tag is skipped: what's inside it joins the deepest element of the
                // tree. Not one that's left out with everything in it (svg, noscript, a form): skipped, its
                // contents would be drawn. It joins the tree at any depth, one at a time, so the tree is at
                // most one deeper for it, and all that's read until its own close goes with it.
                let dropped = HTMLSafe.dropped.contains(name)
                let joins = tree.count <= HTMLParser.maxDepth || (dropped && leftOut == 0)
                open.append((name, attributes, [], !joins))
                if joins {
                    tree.append(open.count - 1)
                    if dropped { leftOut += 1 }
                }
            }
            return true
        }

        /// `<td>` after `<td>`, `<li>` after `<li>`, `<p>` after `<p>`: the one before is over, closed or not.
        private mutating func closeSiblings(of name: String) {
            func closeIfOpen(_ names: Set<String>) {
                if open.count > 1, names.contains(open[open.count - 1].name) { close() }
            }
            switch name {
            case "p": closeIfOpen(["p"])
            case "li": closeIfOpen(["p"]); closeIfOpen(["li"])
            case "dt", "dd": closeIfOpen(["p"]); closeIfOpen(["dt", "dd"])
            case "td", "th": closeIfOpen(["p"]); closeIfOpen(["td", "th"])
            case "tr": closeIfOpen(["p"]); closeIfOpen(["td", "th"]); closeIfOpen(["tr"])
            default: break
            }
        }
    }
}

enum HTMLEntities {
    static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "middot": "·", "bull": "•",
        "copy": "©", "reg": "®", "trade": "™", "hellip": "…", "mdash": "—", "ndash": "–", "rarr": "→", "larr": "←",
        "uarr": "↑", "darr": "↓", "times": "×", "laquo": "«", "raquo": "»", "lsquo": "‘", "rsquo": "’",
        "ldquo": "“", "rdquo": "”", "deg": "°", "check": "✓", "cross": "✗", "star": "☆", "hearts": "♥"
    ]

    /// `&amp;`, `&#183;` and `&#xB7;` as the characters they stand for. Anything else that starts with `&` stays.
    static func decode(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = ""
        var rest = text[...]
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            rest = rest[amp...]
            let body = rest.dropFirst().prefix(10)
            if let semi = body.firstIndex(of: ";") {
                let name = String(body[..<semi])
                var decoded: String?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    decoded = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map(String.init)
                } else if name.hasPrefix("#") {
                    decoded = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map(String.init)
                } else {
                    decoded = named[name]
                }
                if let decoded {
                    out += decoded
                    rest = rest[rest.index(after: semi)...]
                    continue
                }
            }
            out += "&"
            rest = rest.dropFirst()
        }
        return out + rest
    }
}

/// What of a page's HTML Hashbrown lets through. Nothing in it ever runs: there's no web view. This keeps the
/// text of scripts, styles and forms off the page, and keeps links to the kinds of address a note should have.
public enum HTMLSafe {
    /// Dropped with everything inside them. GitHub's own filter list, and what else has no place on a page.
    static let dropped: Set<String> = [
        "script", "style", "iframe", "textarea", "title", "xmp", "noembed", "noframes", "plaintext", "object", "embed",
        "applet", "form", "input", "button", "select", "option", "optgroup", "head", "meta", "link", "base", "frame",
        "frameset", "noscript", "svg", "math", "canvas", "audio", "video", "template", "dialog", "area", "map"
    ]
    static let attributes: Set<String> = ["href", "src", "srcset", "media", "alt", "title", "width", "height", "align", "valign", "colspan", "open", "start"]
    /// The tags read inside a sentence of Markdown (`MDInline.html`). Only names HTML has for text, so
    /// `Array<String>` and `<T>` stay words, and what `dropped` lists stays visible as typed.
    static let inText: Set<String> = [
        "a", "abbr", "b", "br", "cite", "code", "del", "em", "i", "img", "ins", "kbd", "mark", "q", "s", "samp", "small",
        "span", "strike", "strong", "sub", "sup", "tt", "u", "var", "wbr"
    ]
    static let linkSchemes: Set<String> = ["http", "https", "mailto"]
    static let pictureSchemes: Set<String> = ["http", "https"]

    public static func clean(_ nodes: [HTMLNode]) -> [HTMLNode] {
        nodes.compactMap { node in
            guard case .element(let name, let attributes, let children) = node else { return node }
            guard !dropped.contains(name) else { return nil }
            var kept = attributes.filter { self.attributes.contains($0.key) }
            if let link = kept["href"], !allows(link, schemes: linkSchemes) { kept["href"] = nil }
            for key in ["src", "srcset"] {
                if let source = kept[key], !allows(source, schemes: pictureSchemes) { kept[key] = nil }
            }
            return .element(name: name, attributes: kept, children: clean(children))
        }
    }

    /// An address with no scheme (a path, a `#heading`) is fine; one with a scheme must be on the list.
    /// Tabs, line ends and other control characters don't count, as browsers drop them: `java\tscript:` is
    /// `javascript:`.
    static func allows(_ address: String, schemes: Set<String>) -> Bool {
        let trimmed = String(String.UnicodeScalarView(address.unicodeScalars.filter { $0.value > 0x1F && $0.value != 0x7F })).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let colon = trimmed.firstIndex(of: ":") else { return true }
        let before = trimmed[..<colon]
        guard !before.isEmpty, before.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".") }) else { return true }
        return schemes.contains(before.lowercased())
    }
}

// MARK: HTML tags inside a sentence

/// One HTML tag in a sentence of Markdown, read from its text as written.
public struct InlineTag: Equatable, Sendable {
    /// Lowercased. Empty for a comment.
    public let name: String
    public let closing: Bool
    /// What `HTMLSafe` lets through: an `href` or `src` it wouldn't follow isn't here.
    public let attributes: [String: String]
    let selfClosed: Bool

    /// Nil unless `raw` is exactly one tag the parser reads inside text.
    public init?(_ raw: String) {
        guard let (tag, rest) = InlineParser.htmlTag(raw[...]), rest.isEmpty else { return nil }
        if MarkdownComments.parseMarker(tag) != nil {
            closing = false
            selfClosed = false
            name = ""
            attributes = [:]
            return
        }
        closing = tag.hasPrefix("</")
        selfClosed = tag.hasSuffix("/>")
        guard !tag.hasPrefix("<!--") else {
            name = ""
            attributes = [:]
            return
        }
        guard case .element(let name, let attributes, _)? = HTMLSafe.clean(HTMLParser.parse(closing ? "<" + tag.dropFirst(2) : tag)).first else { return nil }
        self.name = name
        self.attributes = attributes
    }
}

/// The tags open at a point in a sentence, and so what they do to the text there.
public struct InlineTagState: Sendable {
    public enum Effect: Equatable, Sendable {
        case none
        case lineBreak
        case picture(HTMLPicture)
    }

    private var open: [InlineTag] = []
    public init() {}

    /// How many tags are open: one more after a tag that opens, fewer after one that closes something.
    public var depth: Int { open.count }

    public mutating func take(_ tag: InlineTag) -> Effect {
        if tag.closing {
            // Closes the nearest one open, and whatever was left open inside it.
            if let match = open.lastIndex(where: { $0.name == tag.name }) { open.removeSubrange(match...) }
            return .none
        }
        switch tag.name {
        case "br": return .lineBreak
        case "img":
            guard let source = tag.attributes["src"], !source.isEmpty else { return .none }
            return .picture(HTMLPicture(source: source, alt: tag.attributes["alt"] ?? "", width: HTMLLength(tag.attributes["width"]),
                                        height: HTMLLength(tag.attributes["height"]), link: link))
        case "", "wbr": return .none
        default:
            if !tag.selfClosed { open.append(tag) }
            return .none
        }
    }

    private func has(_ names: Set<String>) -> Bool { open.contains { names.contains($0.name) } }
    public var bold: Bool { has(["b", "strong"]) }
    public var italic: Bool { has(["i", "em", "cite", "var"]) }
    public var code: Bool { has(["code", "tt", "samp"]) }
    public var key: Bool { has(["kbd"]) }
    public var strike: Bool { has(["s", "del", "strike"]) }
    public var underline: Bool { has(["u", "ins"]) }
    /// -1 below the line, 1 above it.
    public var script: Int { open.last { $0.name == "sub" || $0.name == "sup" }.map { $0.name == "sub" ? -1 : 1 } ?? 0 }
    public var link: String? { open.last { $0.name == "a" && $0.attributes["href"] != nil }?.attributes["href"] }
}

// MARK: HTML as Hashbrown draws it

/// A stretch of text in one style.
public struct HTMLRun: Equatable, Sendable {
    public var text: String
    public var bold = false
    public var italic = false
    public var code = false
    public var strike = false
    /// A key, as `<kbd>` marks it.
    public var key = false
    /// -1 below the line, 1 above it.
    public var script = 0
    public var link: String?

    static let lineBreak = HTMLRun(text: "\n")
    var isBreak: Bool { text == "\n" }
}

public enum HTMLLength: Equatable, Sendable {
    case points(Double)
    /// Of the width the picture or cell sits in.
    case percent(Double)

    init?(_ text: String?) {
        guard let text = text?.trimmingCharacters(in: .whitespaces).lowercased(), !text.isEmpty else { return nil }
        if text.hasSuffix("%"), let value = Double(text.dropLast()) {
            self = .percent(value)
        } else if let value = Double(text.hasSuffix("px") ? String(text.dropLast(2)) : text) {
            self = .points(value)
        } else {
            return nil
        }
    }
}

public struct HTMLPicture: Equatable, Sendable {
    public var source: String
    /// The picture for a dark page, from `<picture><source media="(prefers-color-scheme: dark)">`.
    public var dark: String?
    public var alt = ""
    public var width: HTMLLength?
    public var height: HTMLLength?
    public var link: String?

    public func source(dark isDark: Bool) -> String { isDark ? (dark ?? source) : source }
}

public struct HTMLCell: Equatable, Sendable {
    public var flow: [HTMLFlow]
    public var header = false
    public var width: HTMLLength?
    public var align: Align?
    /// `valign="top"`; a cell's content otherwise sits in the middle of its row.
    public var top = false
    public var span = 1
}

/// HTML as Hashbrown draws it: paragraphs and headings of styled text, rows of pictures, tables, lists and
/// folding sections. A picture always stands on its own line: one in the middle of a sentence breaks the line.
public indirect enum HTMLFlow: Equatable, Sendable {
    /// `heading` is 1 to 6, or 0 for a paragraph.
    case text(runs: [HTMLRun], align: Align?, heading: Int)
    case pictures([HTMLPicture], align: Align?)
    case table(rows: [[HTMLCell]], align: Align?)
    case details(summary: [HTMLRun], body: [HTMLFlow], open: Bool)
    case list(items: [[HTMLFlow]], ordered: Bool)
    case quote([HTMLFlow])
    case code(String)
    case rule
}

public enum HTMLContent {
    /// What a block of raw HTML draws as.
    public static func flow(_ source: String) -> [HTMLFlow] { flow(source, level: 0) }

    /// `level` counts the folding sections this HTML is inside by way of their Markdown.
    static func flow(_ source: String, level: Int) -> [HTMLFlow] {
        if let folding = foldingSection(source, level: level) { return folding }
        let first = source.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let builder = FlowBuilder(markdown: HTMLBlockStart(line: first)?.markdownInside ?? false, level: level)
        builder.walk(HTMLSafe.clean(HTMLParser.parse(source)), FlowBuilder.Style())
        return builder.finish()
    }

    /// A folding section written the usual way (`<details>` and its summary, a blank line, what it folds away,
    /// `</details>` on a line of its own) is read as GitHub reads it: everything after the blank line is
    /// Markdown, so a code sample there keeps its tags as text and a sentence keeps its `<kbd>`. Nil for any
    /// other shape, and past a few sections deep, which are read as HTML throughout.
    private static func foldingSection(_ source: String, level: Int) -> [HTMLFlow]? {
        let lines = source.components(separatedBy: "\n")
        guard level < 8, lines.count > 2, lines[0].drop(while: { $0 == " " }).lowercased().hasPrefix("<details"),
              lines[lines.count - 1].trimmingCharacters(in: .whitespaces).lowercased() == "</details>",
              let blank = lines.firstIndex(where: { $0.allSatisfy(\.isWhitespace) }) else { return nil }
        let head = flow(lines[..<blank].joined(separator: "\n") + "\n</details>", level: level)
        guard head.count == 1, case .details(let summary, let body, let open) = head[0] else { return nil }
        let markdown = lines[(blank + 1)..<(lines.count - 1)].joined(separator: "\n")
        return [.details(summary: summary, body: body + flow(blocks: MarkdownParser.parse(markdown), level: level + 1), open: open)]
    }

    /// A heading cell's pieces with their text set bold.
    static func bold(_ flow: [HTMLFlow]) -> [HTMLFlow] {
        flow.map { item in
            guard case .text(let runs, let align, let heading) = item else { return item }
            return .text(runs: runs.map { run in
                var run = run
                run.bold = true
                return run
            }, align: align, heading: heading)
        }
    }

    /// The text a block of HTML shows, for Find and for what a reader hears.
    public static func plain(_ flow: [HTMLFlow]) -> String {
        flow.map { item -> String in
            switch item {
            case .text(let runs, _, _): return runs.map(\.text).joined()
            case .pictures(let pictures, _): return pictures.map(\.alt).filter { !$0.isEmpty }.joined(separator: " ")
            case .table(let rows, _): return rows.map { $0.map { plain($0.flow) }.joined(separator: "\t") }.joined(separator: "\n")
            case .details(let summary, let body, _): return ([summary.map(\.text).joined()] + [plain(body)]).joined(separator: "\n")
            case .list(let items, _): return items.map(plain).joined(separator: "\n")
            case .quote(let inner): return plain(inner)
            case .code(let text): return text
            case .rule: return ""
            }
        }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// A Markdown table as an HTML one, if any of its cells holds a picture: the PDF exporter's own tables
    /// are for text, and one with pictures in it is drawn the way an HTML table is. Nil for a table of text.
    public static func pictured(align: [Align], header: [MDCell], rows: [[MDCell]]) -> HTMLFlow? {
        func holdsPicture(_ inlines: [MDInline]) -> Bool {
            inlines.contains { inline in
                switch inline {
                case .image: return true
                case .link(let text, _), .reference(let text, _, _, _), .emphasis(let text), .strong(let text), .strike(let text): return holdsPicture(text)
                default: return false
                }
            }
        }
        guard ([header] + rows).joined().contains(where: { holdsPicture($0.inlines) }) else { return nil }
        return table(align: align, header: header, rows: rows)
    }

    /// Markdown's blocks as the pieces HTML is drawn from: what's inside a `<details>` is Markdown wherever a
    /// blank line sets it apart, and it folds away with the rest.
    static func flow(blocks: [MDBlock], level: Int = 0) -> [HTMLFlow] {
        func flow(blocks: [MDBlock]) -> [HTMLFlow] { self.flow(blocks: blocks, level: level) }
        func text(_ inlines: [MDInline], heading: Int = 0, before: [HTMLRun] = []) -> [HTMLFlow] {
            let builder = FlowBuilder(markdown: false, heading: heading, level: level)
            before.forEach { builder.add(HTMLRun: $0) }
            builder.add(inlines, FlowBuilder.Style())
            return builder.finish()
        }
        return blocks.flatMap { block -> [HTMLFlow] in
            switch block {
            case .paragraph(_, let inlines): return text(inlines)
            case .heading(_, let level, let inlines): return text(inlines, heading: level)
            case .list(_, let ordered, _, let items):
                return [.list(items: items.map { item in
                    text(item.inlines, before: item.checked.map { [HTMLRun(text: $0 ? "☑ " : "☐ ")] } ?? []) + flow(blocks: item.children)
                }, ordered: ordered)]
            case .quote(_, let inner): return [.quote(flow(blocks: inner))]
            case .callout(_, _, let title, let inner): return [.quote([.text(runs: [HTMLRun(text: title, bold: true)], align: nil, heading: 0)] + flow(blocks: inner))]
            case .code(_, _, let code): return [.code(code)]
            case .math(_, let latex): return [.code(latex)]
            case .table(_, let align, let header, let rows): return [table(align: align, header: header, rows: rows)]
            case .image(_, let alt, let url): return [.pictures([HTMLPicture(source: url, alt: alt)], align: nil)]
            case .rule: return [.rule]
            case .html(_, let source): return self.flow(source, level: level)
            }
        }
    }

    private static func table(align: [Align], header: [MDCell], rows: [[MDCell]]) -> HTMLFlow {
        func cells(_ row: [MDCell], header: Bool) -> [HTMLCell] {
            row.enumerated().map { column, cell in
                let side = align.indices.contains(column) ? align[column] : .left
                let builder = FlowBuilder(markdown: false, align: side == .left ? nil : side)
                builder.add(cell.inlines, FlowBuilder.Style())
                return HTMLCell(flow: header ? bold(builder.finish()) : builder.finish(), header: header, align: side, top: true)
            }
        }
        return .table(rows: [cells(header, header: true)] + rows.map { cells($0, header: false) }, align: nil)
    }

    /// Every link and picture in a block of HTML, in reading order: its text, where it leads, whether it's a picture.
    public static func links(_ flow: [HTMLFlow]) -> [(text: String, target: String, image: Bool)] {
        var found: [(String, String, Bool)] = []
        func runs(_ runs: [HTMLRun]) {
            // A link's runs, one after another, are one link.
            var last: (target: String, at: Int)?
            for run in runs {
                guard let target = run.link else { last = nil; continue }
                if let same = last, same.target == target {
                    found[same.at].0 += run.text
                } else {
                    last = (target, found.count)
                    found.append((run.text, target, false))
                }
            }
        }
        func visit(_ flow: [HTMLFlow]) {
            for item in flow {
                switch item {
                case .text(let text, _, _): runs(text)
                case .pictures(let pictures, _):
                    for picture in pictures {
                        if let link = picture.link { found.append((picture.alt, link, false)) }
                        found.append((picture.alt, picture.source, true))
                        if let dark = picture.dark { found.append((picture.alt, dark, true)) }
                    }
                case .table(let rows, _): rows.forEach { $0.forEach { visit($0.flow) } }
                case .details(let summary, let body, _): runs(summary); visit(body)
                case .list(let items, _): items.forEach(visit)
                case .quote(let inner): visit(inner)
                case .code, .rule: break
                }
            }
        }
        visit(flow)
        return found
    }
}

/// Turns the elements into what's drawn. Text and pictures gather until something ends their line: a block
/// element, a `<br>` after pictures, or one kind arriving while the other is waiting.
final class FlowBuilder {
    struct Style {
        var bold = false, italic = false, code = false, strike = false, key = false
        var script = 0
        var link: String?
    }

    private let markdown: Bool
    /// How many folding sections' Markdown this is inside. Text there can hold HTML of its own, written as
    /// entities, and that HTML a folding section again: past a few levels the text stays text.
    private let level: Int
    private var out: [HTMLFlow] = []
    private var runs: [HTMLRun] = []
    private var pictures: [HTMLPicture] = []
    private var align: Align?
    private var heading = 0
    /// The HTML tags open in the Markdown text being added (`MDInline.html`).
    private var tags = InlineTagState()

    init(markdown: Bool, align: Align? = nil, heading: Int = 0, level: Int = 0) {
        self.markdown = markdown
        self.align = align
        self.heading = heading
        self.level = level
    }

    /// A run as it stands, ahead of what's added next.
    func add(HTMLRun run: HTMLRun) { runs.append(run) }

    func finish() -> [HTMLFlow] {
        flush()
        return out
    }

    private func inner(_ nodes: [HTMLNode], align: Align? = nil) -> [HTMLFlow] {
        let builder = FlowBuilder(markdown: markdown, align: align ?? self.align, level: level)
        builder.walk(nodes, Style())
        return builder.finish()
    }

    func walk(_ nodes: [HTMLNode], _ style: Style) {
        for node in nodes {
            switch node {
            case .text(let text):
                addText(text, style)
            case .element(let name, let attributes, let children):
                element(name, attributes, children, style)
            }
        }
    }

    private func element(_ name: String, _ attributes: [String: String], _ children: [HTMLNode], _ style: Style) {
        var style = style
        switch name {
        case "br":
            if runs.contains(where: { !$0.text.allSatisfy(\.isWhitespace) }) { runs.append(.lineBreak) } else { flush() }
        case "img":
            add(picture(attributes, dark: nil, link: style.link))
        case "picture":
            // The first source for a dark page, and the <img> for everything else.
            let sources = children.compactMap { child -> [String: String]? in
                if case .element("source", let attributes, _) = child { return attributes }
                return nil
            }
            let dark = sources.first { ($0["media"] ?? "").contains("dark") }?["srcset"]?.split(whereSeparator: { $0 == " " || $0 == "," }).first.map(String.init)
            for case .element("img", let image, _) in children { add(picture(image, dark: dark, link: style.link)) }
        case "a":
            style.link = attributes["href"] ?? style.link
            walk(children, style)
        case "b", "strong": style.bold = true; walk(children, style)
        case "i", "em", "cite", "var": style.italic = true; walk(children, style)
        case "code", "tt", "samp": style.code = true; walk(children, style)
        case "kbd": style.key = true; walk(children, style)
        case "s", "del", "strike": style.strike = true; walk(children, style)
        case "sub": style.script = -1; walk(children, style)
        case "sup": style.script = 1; walk(children, style)
        case "p", "div", "center", "section", "article", "header", "footer", "main", "nav", "aside", "figure", "figcaption",
             "h1", "h2", "h3", "h4", "h5", "h6", "dl", "dt", "dd", "caption", "summary":
            flush()
            let before = (align, heading)
            if name == "center" { align = .center }
            if let own = attributes["align"].flatMap({ Align(rawValue: $0.lowercased()) }) { align = own }
            if name.count == 2, name.first == "h", let level = Int(name.dropFirst()) { heading = level }
            walk(children, style)
            flush()
            (align, heading) = before
        case "hr":
            flush()
            out.append(.rule)
        case "pre":
            flush()
            out.append(.code(Self.text(of: children).trimmingCharacters(in: .newlines)))
        case "blockquote":
            flush()
            out.append(.quote(inner(children)))
        case "ul", "ol":
            flush()
            // What a list or a table has no place for (words straight inside it) shows after it.
            var stray: [HTMLNode] = []
            let items = children.compactMap { child -> [HTMLFlow]? in
                if case .element("li", _, let inside) = child { return inner(inside) }
                stray.append(child)
                return nil
            }
            if !items.isEmpty { out.append(.list(items: items, ordered: name == "ol")) }
            walk(stray, style)
            flush()
        case "details":
            flush()
            var summary: [HTMLRun] = []
            var body: [HTMLNode] = []
            for child in children {
                if case .element("summary", _, let inside) = child, summary.isEmpty {
                    if case .text(let runs, _, _)? = inner(inside).first { summary = runs }
                } else {
                    body.append(child)
                }
            }
            if summary.isEmpty { summary = [HTMLRun(text: "Details")] }
            // Text that a blank line sets apart is Markdown, blocks and all, as GitHub reads it. The rest is
            // HTML, taken a stretch at a time so its text and tags stay on one line together.
            var folded: [HTMLFlow] = []
            var stretch: [HTMLNode] = []
            for node in body {
                if case .text(let text) = node, text.contains("\n\n"), level < 4 {
                    folded += inner(stretch) + HTMLContent.flow(blocks: MarkdownParser.parse(text), level: level + 1)
                    stretch = []
                } else {
                    stretch.append(node)
                }
            }
            out.append(.details(summary: summary, body: folded + inner(stretch), open: attributes["open"] != nil))
        case "table":
            flush()
            var rows: [[HTMLCell]] = []
            var stray: [HTMLNode] = []
            func gather(_ nodes: [HTMLNode]) {
                for node in nodes {
                    guard case .element(let name, _, let inside) = node else { stray.append(node); continue }
                    if name == "tr" {
                        rows.append(inside.compactMap { cell -> HTMLCell? in
                            guard case .element(let kind, let attributes, let content) = cell, kind == "td" || kind == "th" else { stray.append(cell); return nil }
                            let align = attributes["align"].flatMap { Align(rawValue: $0.lowercased()) }
                            return HTMLCell(flow: kind == "th" ? HTMLContent.bold(inner(content, align: align)) : inner(content, align: align), header: kind == "th", width: HTMLLength(attributes["width"]), align: align,
                                            top: attributes["valign"]?.lowercased() == "top", span: max(1, Int(attributes["colspan"] ?? "") ?? 1))
                        })
                    } else if ["thead", "tbody", "tfoot"].contains(name) {
                        gather(inside)
                    } else if !["caption", "colgroup", "col"].contains(name) {
                        stray.append(node)
                    }
                }
            }
            gather(children)
            rows.removeAll(where: \.isEmpty)
            if !rows.isEmpty { out.append(.table(rows: rows, align: attributes["align"].flatMap { Align(rawValue: $0.lowercased()) })) }
            walk(stray, style)
            flush()
        default:
            // A wrapper Hashbrown has no drawing for (<span>, <u>, <small>, an unknown tag): what's inside still shows.
            walk(children, style)
        }
    }

    private static func text(of nodes: [HTMLNode]) -> String {
        nodes.map { node -> String in
            switch node {
            case .text(let text): return text
            case .element("br", _, _): return "\n"
            case .element(_, _, let children): return text(of: children)
            }
        }.joined()
    }

    private func picture(_ attributes: [String: String], dark: String?, link: String?) -> HTMLPicture? {
        guard let source = attributes["src"], !source.isEmpty else { return nil }
        return HTMLPicture(source: source, dark: dark, alt: attributes["alt"] ?? "", width: HTMLLength(attributes["width"]),
                           height: HTMLLength(attributes["height"]), link: link)
    }

    private func add(_ picture: HTMLPicture?) {
        guard let picture else { return }
        flushText()
        pictures.append(picture)
    }

    private func addText(_ text: String, _ style: Style) {
        // In HTML a line end is a space.
        let spaced = String(text.map { $0.isNewline || $0 == "\t" ? " " : $0 })
        guard markdown, !style.code else { return addRun(spaced, style) }
        add(InlineParser.parse(spaced), style)
    }

    /// A line of HTML that isn't a block of its own is still Markdown between its tags.
    func add(_ inlines: [MDInline], _ style: Style) {
        for inline in inlines {
            var style = style
            switch inline {
            case .text(let text): addRun(text, style)
            case .softBreak, .hardBreak: addRun(" ", style)
            case .code(let text): style.code = true; addRun(text, style)
            case .math(let latex): style.code = true; addRun(latex, style)
            case .footnote(let label, let definition): addRun("[^\(label)]" + (definition ? ":" : ""), style)
            case .definition(let raw), .verbatim(let raw): addRun(raw, style)
            case .emphasis(let inner): style.italic = true; add(inner, style)
            case .strong(let inner): style.bold = true; add(inner, style)
            case .strike(let inner): style.strike = true; add(inner, style)
            // Markdown's links and pictures keep to the addresses HTML's own may have.
            case .link(let text, let url), .reference(let text, _, let url, _):
                if HTMLSafe.allows(url, schemes: HTMLSafe.linkSchemes) { style.link = style.link ?? url }
                add(text, style)
            case .wiki(let wiki): add([.text(wiki.words)], style)
            case .image(let alt, let url):
                if HTMLSafe.allows(url, schemes: HTMLSafe.pictureSchemes) {
                    add(HTMLPicture(source: url, alt: alt, link: style.link ?? tags.link))
                } else {
                    addRun(alt, style)
                }
            case .html(let raw):
                guard let tag = InlineTag(raw) else { addRun(raw, style); continue }
                switch tags.take(tag) {
                case .none: break
                case .lineBreak: if runs.contains(where: { !$0.text.allSatisfy(\.isWhitespace) }) { runs.append(.lineBreak) } else { flush() }
                case .picture(var picture):
                    picture.link = picture.link ?? style.link
                    add(picture)
                }
            }
        }
    }

    private func addRun(_ text: String, _ style: Style) {
        guard !text.isEmpty else { return }
        if !text.allSatisfy(\.isWhitespace) { flushPictures() }
        runs.append(HTMLRun(text: text, bold: style.bold || tags.bold, italic: style.italic || tags.italic, code: style.code || tags.code,
                            strike: style.strike || tags.strike, key: style.key || tags.key, script: style.script != 0 ? style.script : tags.script,
                            link: style.link ?? tags.link))
    }

    private func flush() {
        flushText()
        flushPictures()
    }

    private func flushPictures() {
        guard !pictures.isEmpty else { return }
        out.append(.pictures(pictures, align: align))
        pictures = []
    }

    /// Ends the line of text: runs of spaces become one, and the spaces at its ends and around its breaks go.
    private func flushText() {
        var tidy: [HTMLRun] = []
        var spaceBefore = true
        for var run in runs {
            if run.isBreak {
                while let last = tidy.last, last.text.hasSuffix(" ") {
                    tidy[tidy.count - 1].text.removeLast()
                    if tidy[tidy.count - 1].text.isEmpty { tidy.removeLast() }
                }
                if !tidy.isEmpty, tidy.last?.isBreak != true { tidy.append(run) }
                spaceBefore = true
                continue
            }
            var text = ""
            for character in run.text {
                let space = character == " "
                if space, spaceBefore { continue }
                text.append(character)
                spaceBefore = space
            }
            guard !text.isEmpty else { continue }
            run.text = text
            tidy.append(run)
        }
        runs = []
        while let last = tidy.last, last.isBreak || last.text.allSatisfy({ $0 == " " }) { tidy.removeLast() }
        if let last = tidy.indices.last, tidy[last].text.hasSuffix(" ") { tidy[last].text.removeLast() }
        guard !tidy.isEmpty else { return }
        out.append(.text(runs: tidy, align: align, heading: heading))
    }
}
