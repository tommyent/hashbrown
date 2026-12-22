import Foundation

public enum Align: String, Equatable, Sendable {
    case left, center, right
}

public enum CalloutKind: String, CaseIterable, Sendable {
    case note, tip, important, warning, caution

    public init?(tag: String) {
        switch tag.uppercased() {
        case "NOTE": self = .note
        case "TIP": self = .tip
        case "IMPORTANT": self = .important
        case "WARNING": self = .warning
        case "CAUTION": self = .caution
        default: return nil
        }
    }

    public var title: String {
        switch self {
        case .note: "Note"
        case .tip: "Tip"
        case .important: "Important"
        case .warning: "Warning"
        case .caution: "Caution"
        }
    }

    public var tag: String { title.uppercased() }
}

public enum MDInline: Equatable, Sendable {
    case text(String)
    case softBreak
    case hardBreak
    case code(String)
    case emphasis([MDInline])
    case strong([MDInline])
    case strike([MDInline])
    case link(text: [MDInline], url: String)
    case wiki(WikiLink)
    case image(alt: String, url: String)
    case math(String)
    /// One raw HTML tag in the text (`<kbd>`, `</kbd>`, `<br>`, `<img …>`), kept exactly as written: saving
    /// writes it back byte for byte. What it does to the text around it is worked out when it's drawn.
    case html(String)
    /// A GFM footnote: a reference, `[^label]`, or at the start of a paragraph the definition's own label,
    /// `[^label]:`. The definition stays where it's written; its paragraph is the footnote's text.
    case footnote(label: String, definition: Bool)
    /// A link by a reference to a definition elsewhere on the page: `[text][label]`, `[text][]` (label "") or
    /// `[text]` (no label). `url` is the definition's address; saving writes the reference back as it was written.
    /// `written` is the reference as the file has it, when saving it from its words wouldn't give those bytes back
    /// (`[_docs_]` would be `[*docs*]`, which no longer names its definition): until its words change, it's saved so.
    case reference(text: [MDInline], label: String?, url: String, written: String? = nil)
    /// A link reference definition, `[label]: address "title"`: one line at a paragraph's start, kept as written.
    case definition(String)
    /// Markdown the page shows as written and saving writes back as written, because Hashbrown can't draw it yet:
    /// a picture by reference (`![alt][label]`), or a link by reference whose words hold another link.
    case verbatim(String)

    public var plain: String {
        switch self {
        case .footnote(let label, _): return label
        case .text(let s), .verbatim(let s): return s
        case .softBreak, .hardBreak: return "\n"
        case .code(let s): return s
        case .emphasis(let i), .strong(let i), .strike(let i): return i.plain
        case .link(let t, _), .reference(let t, _, _, _): return t.plain
        case .wiki(let link): return link.words
        // A definition isn't words: the references to it are.
        case .definition: return ""
        case .image(let alt, _): return alt
        case .math(let s): return s
        // A tag isn't words, except that `<br>` ends a line.
        case .html(let raw): return InlineTag(raw)?.name == "br" ? "\n" : ""
        }
    }
}

public extension Array where Element == MDInline {
    var plain: String { map(\.plain).joined() }
}

public struct MDListItem: Equatable, Sendable {
    public var checked: Bool?
    public var inlines: [MDInline]
    public var children: [MDBlock]

    public init(checked: Bool?, inlines: [MDInline], children: [MDBlock] = []) {
        self.checked = checked
        self.inlines = inlines
        self.children = children
    }
}

public enum MDBlock: Equatable, Identifiable, Sendable {
    case heading(id: UUID, level: Int, inlines: [MDInline])
    case paragraph(id: UUID, inlines: [MDInline])
    case list(id: UUID, ordered: Bool, start: Int, items: [MDListItem])
    case quote(id: UUID, blocks: [MDBlock])
    case callout(id: UUID, kind: CalloutKind, title: String, blocks: [MDBlock])
    case code(id: UUID, language: String?, text: String)
    case table(id: UUID, align: [Align], header: [MDCell], rows: [[MDCell]])
    case image(id: UUID, alt: String, url: String)
    case math(id: UUID, latex: String)
    case rule(id: UUID)
    /// Raw HTML, kept exactly as written: saving writes `source` back byte for byte. What the page draws is
    /// worked out from it (HTML.swift).
    case html(id: UUID, source: String)

    public var id: UUID {
        switch self {
        case .heading(let id, _, _),
             .paragraph(let id, _),
             .list(let id, _, _, _),
             .quote(let id, _),
             .callout(let id, _, _, _),
             .code(let id, _, _),
             .table(let id, _, _, _),
             .image(let id, _, _),
             .math(let id, _),
             .rule(let id),
             .html(let id, _):
            return id
        }
    }
}

public struct MDCell: Equatable, Sendable {
    public var inlines: [MDInline]
    var source: MDCellSource?
    public init(inlines: [MDInline]) { self.inlines = inlines; source = nil }
    init(inlines: [MDInline], source: MDCellSource) { self.inlines = inlines; self.source = source }
    public var plain: String { inlines.plain }
    public static func == (lhs: MDCell, rhs: MDCell) -> Bool { lhs.inlines == rhs.inlines }
}

struct MDCellSource: Sendable {
    let row: UUID
    let column: Int
    let count: Int
    let raw: String
    let prefix: String
    let suffix: String
    let original: [MDInline]
    var separator: String? = nil
    var alignment: [Align]? = nil
}

/// A top-level block as the author wrote it, and how the serializer would write it back.
public struct MDSource: Equatable, Sendable {
    public let raw: String
    public let canonical: String
    /// The text between the block before it and this one (blank lines, usually), which block that was, and
    /// what kind each was, since a gap with no blank line is only safe between the same kinds of block.
    public var gap = "\n\n"
    public var previous: UUID?
    public var kinds: (previous: String, own: String) = ("", "")
    /// The line of the file the block starts on, counting from 1, as it was read. (Not part of what makes two
    /// sources equal: it says where, not what.)
    public var line = 0
    /// Offsets of the visible blocks inside a quote, including nested quotes in reading order.
    var quoteOffsets: [Int] = []

    public static func == (a: MDSource, b: MDSource) -> Bool {
        a.raw == b.raw && a.canonical == b.canonical && a.gap == b.gap && a.previous == b.previous && a.kinds == b.kinds
    }
}

public extension MDBlock {
    /// The language of the code block that holds a file's YAML front matter. It's written back between
    /// `---` lines, not fenced. It has a space in it, so no fenced block's language can be mistaken for it.
    static let frontMatter = "front matter"

    /// The case's name, to tell whether a block changed kind.
    var kindName: String {
        switch self {
        case .heading: "heading"
        case .paragraph: "paragraph"
        case .list: "list"
        case .quote: "quote"
        case .callout: "callout"
        case .code: "code"
        case .table: "table"
        case .image: "image"
        case .math: "math"
        case .rule: "rule"
        case .html: "html"
        }
    }
}

/// How the file was laid out around its blocks, so saving an edit doesn't restyle the rest of it.
public struct MDLayout: Equatable, Sendable {
    public var leading = ""
    public var trailing = "\n"
    public var lineEnding = "\n"
    public var byteOrderMark = false
    public init() {}
}

public struct MDDocument: Equatable, Sendable {
    public var blocks: [MDBlock]
    /// Original text per parsed block, so saving an edit leaves every untouched block byte-for-byte.
    public var sources: [UUID: MDSource]
    public var layout: MDLayout
    public init(blocks: [MDBlock] = [], sources: [UUID: MDSource] = [:], layout: MDLayout = MDLayout()) {
        self.blocks = blocks
        self.sources = sources
        self.layout = layout
    }

    /// `definitions`: addresses by `MarkdownParser.referenceKey` from outside the text (the page a table cell
    /// or a callout is on), for references the text doesn't define itself.
    public static func parse(_ text: String, definitions: [String: String] = [:]) -> MDDocument {
        MarkdownParser.document(text, definitions: definitions)
    }

    /// The page's link reference definitions, by `MarkdownParser.referenceKey`.
    public var definitions: [String: String] { MarkdownParser.definitions(in: blocks) }
}

public enum MarkdownParser {
    public static func parse(_ text: String, definitions: [String: String] = [:]) -> [MDBlock] {
        document(text, definitions: definitions).blocks
    }

    /// A line that could open or close a code fence: its character, how many of them, and whether anything
    /// follows them. A fence is closed only by one of the same character, at least as long, with nothing after.
    static func fence(_ line: String) -> (mark: Character, length: Int, bare: Bool)? {
        let text = line.drop { $0 == " " }
        guard line.count - text.count < 4, let mark = text.first, mark == "`" || mark == "~" else { return nil }
        let run = text.prefix { $0 == mark }
        guard run.count >= 3 else { return nil }
        return (mark, run.count, text.dropFirst(run.count).allSatisfy(\.isWhitespace))
    }

    /// A line without its code spans. A run of backticks opens a span that the next run of the same length
    /// closes, so `` `a` ``, ``` ``a`` ``` and a span holding shorter runs all go; a run with no partner is
    /// only backticks, and what follows it stays.
    static func outsideCode(_ line: Substring) -> String {
        var out = ""
        var rest = line
        while let tick = rest.firstIndex(of: "`") {
            out += rest[..<tick]
            let run = rest[tick...].prefix { $0 == "`" }
            let after = rest[tick...].dropFirst(run.count)
            var scan = after
            var closed: Substring?
            while let next = scan.firstIndex(of: "`") {
                let other = scan[next...].prefix { $0 == "`" }
                scan = scan[next...].dropFirst(other.count)
                if other.count == run.count { closed = scan; break }
            }
            if let closed {
                out += " "
                rest = closed
            } else {
                out += run
                rest = after
            }
        }
        return out + rest
    }

    /// How many `<details>` a stretch of text opens, less how many it closes. Only real tags count, and which
    /// those are is GitHub's reading (its answers are in the tests).
    /// - `raw`, a line of HTML, is read as an HTML parser reads it: a tag runs from its name to the next `>`
    ///   outside a quoted value. So `</details id="x">` and `</details and so on>` close, `</detailsing>` is
    ///   another tag, and a `</details>` in an attribute's value is only that value.
    /// - Otherwise it's a paragraph, read as Markdown: a backslash takes the `<` away, a link's or picture's
    ///   address and title and a picture's description hold no tags, and a tag is one only as CommonMark
    ///   writes it (`</details id="x">`, `</details/>` and a `<details` with no `>` are text).
    static func foldingTags(_ text: String, raw: Bool) -> Int {
        var count = 0
        var rest = text[...]
        var brackets = 0
        while let character = rest.first {
            if character == "<", let tag = tag(rest, raw: raw) {
                if tag.name == "details" { count += tag.closes ? -1 : 1 }
                rest = tag.rest
                continue
            }
            if !raw {
                if character == "\\" {
                    rest = rest.dropFirst(2)
                    continue
                }
                // A picture's or a link's brackets are followed for a thousand bytes and no further: without
                // a limit, a page of `![` or `[a](` was read to its end from each one.
                if character == "!", rest.dropFirst().first == "[", let after = picture(rest.dropFirst(2).utf8.prefix(1000)) {
                    rest = rest[after...]
                    continue
                }
                if character == "[" { brackets += 1 }
                if character == "]", brackets > 0 {
                    brackets -= 1
                    if let after = linkTail(rest.dropFirst().utf8.prefix(1000)) {
                        rest = rest[after...]
                        continue
                    }
                }
            }
            rest = rest.dropFirst()
        }
        return count
    }

    /// The tag `s` starts with, if it does: its name, whether it's a closing one, and what comes after it.
    private static func tag(_ s: Substring, raw: Bool) -> (name: String, closes: Bool, rest: Substring)? {
        var i = s.index(after: s.startIndex)
        let closes = i < s.endIndex && s[i] == "/"
        if closes { i = s.index(after: i) }
        let start = i
        guard i < s.endIndex, s[i].isASCII, s[i].isLetter else { return nil }
        while i < s.endIndex, !s[i].isWhitespace, s[i] != "/", s[i] != ">" {
            // In a sentence a name is letters, digits and hyphens: `<https://example.com>` is no tag.
            if !raw, !(s[i].isASCII && (s[i].isLetter || s[i].isNumber || s[i] == "-")) { return nil }
            i = s.index(after: i)
        }
        let name = s[start..<i].lowercased()
        var quote: Character?
        /// Set after an `=`, where a quote opens a value; anywhere else a quote is only a character.
        var value = false
        while i < s.endIndex {
            let character = s[i]
            if let open = quote {
                if character == open { quote = nil }
            } else if character == ">" {
                return (name, closes, s[s.index(after: i)...])
            } else if value, character == "\"" || character == "'" {
                quote = character
            } else if !raw, character == "<" || (closes && character != " " && character != "\t") {
                return nil
            }
            if !character.isWhitespace { value = character == "=" }
            i = s.index(after: i)
        }
        // shortcut: a tag of raw HTML that runs past its line (`<details` and `open>` under it) counts where
        // it starts, and a quoted value isn't followed over the line; read the block whole if a file needs it.
        return raw ? (name, closes, s[s.endIndex...]) : nil
    }

    // Brackets, quotes and spaces are all ASCII, so these three read bytes: reading characters took a second
    // over a page of `[a](`.

    /// Where a picture ends, given the text after its `![`. Nil if it isn't one.
    private static func picture(_ s: Substring.UTF8View) -> String.Index? {
        var depth = 0
        var i = s.startIndex
        while i < s.endIndex {
            switch s[i] {
            case UInt8(ascii: "\\"):
                i = s.index(i, offsetBy: 2, limitedBy: s.endIndex) ?? s.endIndex
                continue
            case UInt8(ascii: "["):
                depth += 1
            case UInt8(ascii: "]"):
                if depth == 0 { return linkTail(s[s.index(after: i)...]) }
                depth -= 1
            default:
                break
            }
            i = s.index(after: i)
        }
        return nil
    }

    /// Where a link's `(address "title")` ends, given the text after its `]`. Nil if that isn't one.
    fileprivate static func linkTail(_ s: Substring.UTF8View) -> String.Index? {
        func space(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09...0x0D).contains(byte) }
        guard s.first == UInt8(ascii: "(") else { return nil }
        var rest = s.dropFirst().drop(while: space)
        if rest.first == UInt8(ascii: "<") {
            guard let end = rest.dropFirst().firstIndex(where: { $0 == UInt8(ascii: ">") || $0 == UInt8(ascii: "<") || $0 == UInt8(ascii: "\n") }),
                  rest[end] == UInt8(ascii: ">") else { return nil }
            rest = rest[rest.index(after: end)...]
        } else {
            var depth = 0
            var i = rest.startIndex
            scan: while i < rest.endIndex {
                switch rest[i] {
                case UInt8(ascii: "\\"):
                    i = rest.index(i, offsetBy: 2, limitedBy: rest.endIndex) ?? rest.endIndex
                    continue
                case UInt8(ascii: "("):
                    depth += 1
                case UInt8(ascii: ")"):
                    if depth == 0 { break scan }
                    depth -= 1
                case let byte where space(byte):
                    break scan
                default:
                    break
                }
                i = rest.index(after: i)
            }
            rest = rest[i...]
        }
        let spaced = rest.drop(while: space)
        if spaced.startIndex != rest.startIndex, let open = spaced.first, let close = quoted(open) {
            var i = spaced.index(after: spaced.startIndex)
            while i < spaced.endIndex, spaced[i] != close {
                i = spaced[i] == UInt8(ascii: "\\") ? spaced.index(i, offsetBy: 2, limitedBy: spaced.endIndex) ?? spaced.endIndex : spaced.index(after: i)
            }
            guard i < spaced.endIndex else { return nil }
            rest = spaced[spaced.index(after: i)...].drop(while: space)
        } else {
            rest = spaced
        }
        return rest.first == UInt8(ascii: ")") ? rest.index(after: rest.startIndex) : nil
    }

    /// The byte that ends a link's title opened by `open`.
    private static func quoted(_ open: UInt8) -> UInt8? {
        switch open {
        case UInt8(ascii: "\""), UInt8(ascii: "'"): return open
        case UInt8(ascii: "("): return UInt8(ascii: ")")
        default: return nil
        }
    }

    /// A link's definition, `[label]: address "title"`, which only the start of a paragraph or a list item can be:
    /// its label and its address, which can be `<in angle brackets>` with spaces in it. `[^label]:` is a footnote's
    /// definition, never a link's, however short its text.
    static func linkDefinition(_ line: String) -> (label: String, url: String)? {
        let text = line.drop { $0 == " " }
        guard line.count - text.count < 4, text.first == "[", let end = text.range(of: "]:") else { return nil }
        let label = text[..<end.lowerBound].dropFirst()
        guard label.first != "^", !label.contains(where: { $0 == "[" || $0 == "]" }), label.contains(where: { !$0.isWhitespace }) else { return nil }
        let rest = text[end.upperBound...].trimmingCharacters(in: .whitespaces)
        let address: Substring
        let after: Substring
        if rest.first == "<", let close = rest.firstIndex(of: ">") {
            address = rest[rest.index(after: rest.startIndex)..<close]
            after = rest[rest.index(after: close)...]
        } else {
            let space = rest.firstIndex(where: \.isWhitespace) ?? rest.endIndex
            address = rest[..<space]
            after = rest[space...]
        }
        let title = after.trimmingCharacters(in: .whitespaces)
        guard !address.isEmpty, title.isEmpty || (title.utf8.count > 1 && quoted(title.utf8.first!) == title.utf8.last) else { return nil }
        return (String(label), String(address))
    }

    static func isLinkDefinition(_ line: String) -> Bool { linkDefinition(line) != nil }

    /// What a reference's label is matched by: as in CommonMark, neither case nor runs of spaces count.
    static func referenceKey(_ label: String) -> String {
        label.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    /// What a reference is found by: its label, or with none (`[text]`, `[text][]`) its words as the file has them.
    static func referenceKey(words: String, label: String?) -> String {
        referenceKey(label.flatMap { $0.isEmpty ? nil : $0 } ?? words)
    }

    /// A reference's words as the file has them: `written`'s, or with nothing written, `saved`, what saving its
    /// words gives.
    static func writtenWords(_ saved: String, label: String?, written: String?) -> String {
        written.map { String($0.dropFirst().dropLast(1 + (label.map { $0.count + 2 } ?? 0))) } ?? saved
    }

    /// Each definition's address by its label's key; the first definition of a label wins, as in CommonMark.
    static func definitions(in blocks: [MDBlock]) -> [String: String] {
        var found: [String: String] = [:]
        func collect(_ inlines: [MDInline]) {
            for case .definition(let line) in inlines {
                guard let (label, url) = linkDefinition(line) else { continue }
                let key = referenceKey(label)
                if found[key] == nil { found[key] = url }
            }
        }
        func visit(_ blocks: [MDBlock]) {
            for block in blocks {
                switch block {
                case .paragraph(_, let inlines):
                    collect(inlines)
                case .list(_, _, _, let items):
                    for item in items {
                        collect(item.inlines)
                        visit(item.children)
                    }
                case .quote(_, let inner), .callout(_, _, _, let inner):
                    visit(inner)
                default:
                    break
                }
            }
        }
        visit(blocks)
        return found
    }

    /// The blocks with each link by reference going where `definitions` say, for after a definition's address
    /// is edited. A table's cells keep theirs until the page reads the table again.
    static func following(_ definitions: [String: String], in list: [MDBlock]) -> [MDBlock] {
        turningReferences(in: list, tables: false) { text, label, url, written in
            let key = referenceKey(words: writtenWords(MarkdownSerializer.serializeInlines(text), label: label, written: written), label: label)
            return .reference(text: text, label: label, url: definitions[key] ?? url, written: written)
        }
    }

    /// The blocks with each link by reference written with its address, for a page that may define its label
    /// differently, or not at all.
    static func spellingOutReferences(in list: [MDBlock]) -> [MDBlock] {
        // A definition can have a space in its address, `<my file.md>`; in a link it would end there.
        turningReferences(in: list, tables: true) { text, _, url, _ in .link(text: text, url: url.replacingOccurrences(of: " ", with: "%20")) }
    }

    private static func turningReferences(in list: [MDBlock], tables: Bool,
                                          _ turn: (_ text: [MDInline], _ label: String?, _ url: String, _ written: String?) -> MDInline) -> [MDBlock] {
        func inlines(_ list: [MDInline]) -> [MDInline] {
            list.map { inline in
                switch inline {
                case .reference(let text, let label, let url, let written): return turn(text, label, url, written)
                case .emphasis(let inner): return .emphasis(inlines(inner))
                case .strong(let inner): return .strong(inlines(inner))
                case .strike(let inner): return .strike(inlines(inner))
                case .link(let text, let url): return .link(text: inlines(text), url: url)
                default: return inline
                }
            }
        }
        func blocks(_ list: [MDBlock]) -> [MDBlock] {
            list.map { block in
                switch block {
                case .paragraph(let id, let words): return .paragraph(id: id, inlines: inlines(words))
                case .heading(let id, let level, let words): return .heading(id: id, level: level, inlines: inlines(words))
                case .list(let id, let ordered, let start, let items):
                    return .list(id: id, ordered: ordered, start: start,
                                 items: items.map { MDListItem(checked: $0.checked, inlines: inlines($0.inlines), children: blocks($0.children)) })
                case .quote(let id, let inner): return .quote(id: id, blocks: blocks(inner))
                case .callout(let id, let kind, let title, let inner): return .callout(id: id, kind: kind, title: title, blocks: blocks(inner))
                case .table(let id, let align, let header, let rows) where tables:
                    func cells(_ row: [MDCell]) -> [MDCell] {
                        row.map { cell in
                            var cell = cell
                            cell.inlines = inlines(cell.inlines)
                            return cell
                        }
                    }
                    return .table(id: id, align: align, header: cells(header), rows: rows.map(cells))
                default: return block
                }
            }
        }
        return blocks(list)
    }

    static func document(_ text: String, definitions: [String: String] = [:]) -> MDDocument {
        var layout = MDLayout()
        if text.contains("\r\n") { layout.lineEnding = "\r\n" }
        var normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if normalized.hasPrefix("\u{feff}") {
            normalized.removeFirst()
            layout.byteOrderMark = true
        }
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var parser = BlockParser(lines: lines, definitions: definitions)
        var blocks = parser.parse()
        // A reference can come before its definition, so a page that defines labels is read again knowing them.
        let own = MarkdownParser.definitions(in: blocks)
        if own.contains(where: { definitions[$0.key] == nil }) {
            parser = BlockParser(lines: lines, definitions: definitions.merging(own) { outside, _ in outside })
            blocks = parser.parse()
        }
        var sources: [UUID: MDSource] = [:]
        var previous: (id: UUID, end: Int, kind: String)?
        for block in blocks {
            guard let span = parser.spans[block.id] else { continue }
            var source = MDSource(raw: lines[span].joined(separator: "\n"), canonical: MarkdownSerializer.serialize([block]))
            source.line = span.lowerBound + 1
            source.quoteOffsets = parser.quoteOffsets[block.id] ?? []
            if let previous {
                source.gap = "\n" + lines[previous.end..<span.lowerBound].map { $0 + "\n" }.joined()
                source.previous = previous.id
                source.kinds = (previous.kind, block.kindName)
            } else {
                layout.leading = lines[..<span.lowerBound].map { $0 + "\n" }.joined()
            }
            sources[block.id] = source
            previous = (block.id, span.upperBound, block.kindName)
        }
        if let previous { layout.trailing = lines[previous.end...].map { "\n" + $0 }.joined() }
        return MDDocument(blocks: blocks, sources: sources, layout: layout)
    }
}

final class BlockParser {
    let lines: [String]
    var index = 0
    /// The lines each top-level block came from, less trailing blank lines.
    private(set) var spans: [UUID: Range<Int>] = [:]
    private(set) var quoteOffsets: [UUID: [Int]] = [:]
    /// Link reference definitions' addresses by `MarkdownParser.referenceKey`, which references are read with.
    let definitions: [String: String]

    init(lines: [String], definitions: [String: String] = [:]) {
        self.lines = lines
        self.definitions = definitions
    }

    func parse() -> [MDBlock] {
        var blocks: [MDBlock] = []
        if let front = parseFrontMatter() {
            blocks.append(front)
            spans[front.id] = 0..<index
        }
        while index < lines.count {
            if isBlank(lines[index]) {
                index += 1
                continue
            }
            let start = index
            let block = parseFence() ?? parseDisplayMath() ?? parseHeading() ?? parseRule() ?? parseTable() ?? parseList(minIndent: 0) ?? parseQuote() ?? parseHTML() ?? parseParagraph()
            blocks.append(block)
            var end = index
            while end > start, isBlank(lines[end - 1]) { end -= 1 }
            spans[block.id] = start..<end
        }
        return blocks
    }

    private func isBlank(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func indent(of line: String) -> Int {
        var n = 0
        for ch in line {
            if ch == " " { n += 1 } else if ch == "\t" { n += 4 } else { break }
        }
        return n
    }

    private func parseHeading() -> MDBlock? {
        let line = lines[index]
        guard line.first == "#" else { return nil }
        var level = 0
        for ch in line {
            if ch == "#", level < 7 { level += 1 } else { break }
        }
        guard (1...6).contains(level) else { return nil }
        let after = line.dropFirst(level)
        guard after.first == " " || after.first == "\t" || after.isEmpty else { return nil }
        var text = after.trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("#") {
            let trimmed = text.dropLast().trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || text.hasSuffix(" #") || text.hasSuffix("\t#") || trimmed.last != "#" {
                text = String(trimmed)
            } else { break }
        }
        text = text.trimmingCharacters(in: .whitespaces)
        index += 1
        return .heading(id: UUID(), level: level, inlines: InlineParser.parse(text, definitions: definitions))
    }

    private func parseRule() -> MDBlock? {
        let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 3 else { return nil }
        let chars = Set(trimmed.filter { !$0.isWhitespace })
        guard chars.count == 1, let mark = chars.first, "-*_".contains(mark) else { return nil }
        let only = trimmed.filter { !$0.isWhitespace }
        guard only.count >= 3 else { return nil }
        index += 1
        return .rule(id: UUID())
    }

    private func parseFence() -> MDBlock? {
        let line = lines[index]
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let mark = trimmed.first, mark == "`" || mark == "~" else { return nil }
        var count = 0
        for ch in trimmed {
            if ch == mark { count += 1 } else { break }
        }
        guard count >= 3 else { return nil }
        let info = trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces)
        if mark == "`", info.contains("`") { return nil }
        index += 1
        var body: [String] = []
        while index < lines.count {
            let candidate = lines[index].trimmingCharacters(in: .whitespaces)
            if candidate.first == mark {
                var close = 0
                for ch in candidate {
                    if ch == mark { close += 1 } else { break }
                }
                let rest = candidate.dropFirst(close).trimmingCharacters(in: .whitespaces)
                if close >= count, rest.isEmpty {
                    index += 1
                    break
                }
            }
            body.append(lines[index])
            index += 1
        }
        let text = body.joined(separator: "\n")
        let language = info.split(whereSeparator: \.isWhitespace).first.map(String.init)
        if let language, ["math", "latex", "tex"].contains(language.lowercased()) {
            return .math(id: UUID(), latex: text)
        }
        return .code(id: UUID(), language: language.flatMap { $0.isEmpty ? nil : $0 }, text: text)
    }

    private func parseDisplayMath() -> MDBlock? {
        let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
        if trimmed == "$$" {
            index += 1
            var body: [String] = []
            while index < lines.count {
                if lines[index].trimmingCharacters(in: .whitespaces) == "$$" {
                    index += 1
                    break
                }
                body.append(lines[index])
                index += 1
            }
            return .math(id: UUID(), latex: body.joined(separator: "\n"))
        }
        if trimmed.hasPrefix("$$"), trimmed.hasSuffix("$$"), trimmed.count > 4 {
            let inner = String(trimmed.dropFirst(2).dropLast(2))
            index += 1
            return .math(id: UUID(), latex: inner)
        }
        if trimmed.hasPrefix("\\["), trimmed.hasSuffix("\\]"), trimmed.count > 4 {
            index += 1
            return .math(id: UUID(), latex: String(trimmed.dropFirst(2).dropLast(2)))
        }
        return nil
    }

    private func parseTable() -> MDBlock? {
        guard index + 1 < lines.count else { return nil }
        let headerLine = lines[index]
        guard headerLine.contains("|") else { return nil }
        guard let aligns = separatorAligns(lines[index + 1]) else { return nil }
        let headerCells = splitRow(headerLine)
        guard !headerCells.isEmpty else { return nil }
        let separatorLine = lines[index + 1]
        index += 2
        var rows: [[MDCell]] = []
        while index < lines.count {
            let line = lines[index]
            if isBlank(line) || !line.contains("|") { break }
            if isBlockStart(line, allowTable: false) && !line.contains("|") { break }
            // A row of empty cells is a row: GitHub keeps it, and it's what a new row is until it's typed in.
            // A pipe alone ends the table, as it does there.
            if line.trimmingCharacters(in: .whitespaces) == "|" { break }
            let cells = splitRow(line)
            rows.append(pad(cells, from: line, to: max(headerCells.count, aligns.count)))
            index += 1
        }
        let width = max(headerCells.count, aligns.count, rows.map(\.count).max() ?? 0)
        var header = pad(headerCells, from: headerLine, to: width)
        let align = (0..<width).map { aligns.indices.contains($0) ? aligns[$0] : .left }
        for column in header.indices {
            header[column].source?.separator = separatorLine
            header[column].source?.alignment = align
        }
        let paddedRows = rows.map { padCells($0, to: width) }
        return .table(id: UUID(), align: align, header: header, rows: paddedRows)
    }

    private func pad(_ cells: [String], from line: String, to width: Int) -> [MDCell] {
        let original = rawRow(line)
        let row = UUID()
        var result = cells.enumerated().map { column, value -> MDCell in
            let inlines = InlineParser.parse(value, definitions: definitions)
            guard original.cells.count == cells.count else { return MDCell(inlines: inlines) }
            return MDCell(inlines: inlines, source: MDCellSource(row: row, column: column, count: cells.count,
                raw: original.cells[column], prefix: original.prefix, suffix: original.suffix, original: inlines))
        }
        while result.count < width { result.append(MDCell(inlines: [])) }
        if result.count > width { result = Array(result.prefix(width)) }
        return result
    }

    private func padCells(_ cells: [MDCell], to width: Int) -> [MDCell] {
        var result = cells
        while result.count < width { result.append(MDCell(inlines: [])) }
        if result.count > width { result = Array(result.prefix(width)) }
        return result
    }

    private func separatorAligns(_ line: String) -> [Align]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-"), trimmed.contains("|") || trimmed.contains("-") else { return nil }
        let cells = splitRow(trimmed)
        guard !cells.isEmpty else { return nil }
        var aligns: [Align] = []
        for cell in cells {
            let s = cell.trimmingCharacters(in: .whitespaces)
            guard !s.isEmpty, s.allSatisfy({ $0 == ":" || $0 == "-" || $0 == " " }), s.contains("-") else { return nil }
            let left = s.hasPrefix(":")
            let right = s.hasSuffix(":")
            if left && right { aligns.append(.center) }
            else if right { aligns.append(.right) }
            else { aligns.append(.left) }
        }
        return aligns
    }

    private func splitRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|"), !s.hasSuffix("\\|") { s.removeLast() }
        var cells: [String] = []
        var current = ""
        var escaped = false
        for ch in s {
            if escaped {
                // `\|` is a pipe inside the cell. Other escapes stay for the cell's own inline parse.
                if ch != "|" { current.append("\\") }
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                continue
            }
            current.append(ch)
        }
        // A backslash ending a row without a closing pipe escapes nothing; it's text.
        if escaped { current.append("\\") }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    /// The source between separators, including its escapes and spacing, for cells the edit never touches.
    private func rawRow(_ line: String) -> (prefix: String, cells: [String], suffix: String) {
        guard let start = line.firstIndex(where: { !$0.isWhitespace }),
              let end = line.lastIndex(where: { !$0.isWhitespace }) else { return ("", [line], "") }
        var prefix = String(line[..<start])
        var suffix = String(line[line.index(after: end)...])
        var body = String(line[start...end])
        if body.hasPrefix("|") { body.removeFirst(); prefix += "|" }
        if body.hasSuffix("|"), !body.hasSuffix("\\|") { body.removeLast(); suffix = "|" + suffix }
        var cells: [String] = []
        var begin = body.startIndex
        var escaped = false
        for index in body.indices {
            let ch = body[index]
            if escaped { escaped = false; continue }
            if ch == "\\" { escaped = true; continue }
            if ch == "|" {
                cells.append(String(body[begin..<index]))
                begin = body.index(after: index)
            }
        }
        cells.append(String(body[begin...]))
        return (prefix, cells, suffix)
    }

    private struct Marker {
        var indent: Int
        var ordered: Bool
        var number: Int
        var text: String
    }

    private func listMarker(_ line: String) -> Marker? {
        let spaces = indent(of: line)
        var rest = line.dropFirst(min(spaces, line.count))
        if rest.hasPrefix("\t") { rest = rest.dropFirst() }
        if let ch = rest.first, "-+*".contains(ch) {
            let after = rest.dropFirst()
            guard after.first == " " || after.first == "\t" else { return nil }
            let text = after.dropFirst().trimmingCharacters(in: .whitespaces) == after.dropFirst()
                ? String(after.dropFirst())
                : String(after.drop(while: \.isWhitespace))
            return Marker(indent: spaces, ordered: false, number: 1, text: text)
        }
        var digits = ""
        var cursor = rest.startIndex
        while cursor < rest.endIndex, rest[cursor].isNumber {
            digits.append(rest[cursor])
            cursor = rest.index(after: cursor)
        }
        // CommonMark allows at most nine digits, which also keeps the number far from Int's limit.
        guard !digits.isEmpty, digits.count <= 9, cursor < rest.endIndex, rest[cursor] == "." || rest[cursor] == ")" else { return nil }
        let afterMark = rest.index(after: cursor)
        guard afterMark < rest.endIndex, rest[afterMark] == " " || rest[afterMark] == "\t" else { return nil }
        let text = String(rest[rest.index(after: afterMark)...])
        return Marker(indent: spaces, ordered: true, number: Int(digits) ?? 1, text: text)
    }

    private func parseList(minIndent: Int) -> MDBlock? {
        guard let first = listMarker(lines[index]), first.indent >= minIndent else { return nil }
        let base = first.indent
        let ordered = first.ordered
        let start = first.number
        var items: [MDListItem] = []
        while index < lines.count {
            guard let marker = listMarker(lines[index]) else { break }
            if marker.indent < base { break }
            if marker.indent > base {
                guard !items.isEmpty, let nested = parseList(minIndent: marker.indent) else { break }
                items[items.count - 1].children.append(nested)
                continue
            }
            if marker.ordered != ordered { break }
            index += 1
            var parts = [marker.text]
            while index < lines.count {
                let line = lines[index]
                if isBlank(line) { break }
                if listMarker(line) != nil { break }
                if isBlockStart(line, allowTable: true), indent(of: line) <= base { break }
                parts.append(line.trimmingCharacters(in: .whitespaces))
                index += 1
            }
            let (checked, body) = taskSplit(parts.joined(separator: "\n"))
            items.append(MDListItem(checked: checked, inlines: openingWithDefinitions(body)))
        }
        guard !items.isEmpty else { return nil }
        return .list(id: UUID(), ordered: ordered, start: start, items: items)
    }

    private func taskSplit(_ text: String) -> (Bool?, String) {
        if text.hasPrefix("[ ] ") || text.hasPrefix("[ ]\t") { return (false, String(text.dropFirst(4))) }
        if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") || text.hasPrefix("[x]\t") || text.hasPrefix("[X]\t") {
            return (true, String(text.dropFirst(4)))
        }
        return (nil, text)
    }

    /// A list item's words, which can open with link reference definitions as a paragraph can, each of those
    /// lines kept as written.
    private func openingWithDefinitions(_ text: String) -> [MDInline] {
        var rest = text.split(separator: "\n", omittingEmptySubsequences: false)[...]
        var inlines: [MDInline] = []
        while let line = rest.first, MarkdownParser.isLinkDefinition(String(line)) {
            if !inlines.isEmpty { inlines.append(.hardBreak) }
            inlines.append(.definition(String(line)))
            rest = rest.dropFirst()
        }
        guard !rest.isEmpty else { return inlines }
        return inlines + (inlines.isEmpty ? [] : [.hardBreak]) + InlineParser.parse(rest.joined(separator: "\n"), definitions: definitions)
    }

    private func parseQuote() -> MDBlock? {
        guard quoteText(lines[index]) != nil else { return nil }
        var inner: [String] = []
        while index < lines.count {
            if let text = quoteText(lines[index]) {
                inner.append(text)
                index += 1
                continue
            }
            // A blank line joins quotes, except before a new callout: `> [!NOTE]` then `> [!CAUTION]` are two.
            if isBlank(lines[index]), index + 1 < lines.count, let next = quoteText(lines[index + 1]),
               !next.trimmingCharacters(in: .whitespaces).hasPrefix("[!") {
                inner.append("")
                index += 1
                continue
            }
            break
        }
        let nested = BlockParser(lines: inner, definitions: definitions)
        let blocks = nested.parse()
        if let callout = callout(from: blocks) { return callout }
        let id = UUID()
        quoteOffsets[id] = blocks.flatMap { child -> [Int] in
            let start = nested.spans[child.id]?.lowerBound ?? 0
            return (nested.quoteOffsets[child.id] ?? [0]).map { start + $0 }
        }
        return .quote(id: id, blocks: blocks)
    }

    private func quoteText(_ line: String) -> String? {
        guard line.hasPrefix(">") else { return nil }
        var rest = line.dropFirst()
        if rest.first == " " { rest = rest.dropFirst() }
        return String(rest)
    }

    private func callout(from blocks: [MDBlock]) -> MDBlock? {
        guard case .paragraph(_, let inlines) = blocks.first else { return nil }
        let plain = inlines.plain
        let firstLine = plain.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? plain
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("[!"), let end = trimmed.firstIndex(of: "]") else { return nil }
        let tagStart = trimmed.index(trimmed.startIndex, offsetBy: 2)
        guard tagStart < end else { return nil }
        let tag = String(trimmed[tagStart..<end])
        guard let kind = CalloutKind(tag: tag) else { return nil }
        let after = trimmed[trimmed.index(after: end)...].trimmingCharacters(in: .whitespaces)
        let title = after.isEmpty ? kind.title : after
        var rest = Array(blocks.dropFirst())
        // The body after the title line keeps its parsed inlines; going through plain text would drop links.
        let lineBreak = inlines.firstIndex { inline in
            if case .softBreak = inline { return true }
            if case .hardBreak = inline { return true }
            return false
        }
        if let lineBreak {
            let remainder = Array(inlines[inlines.index(after: lineBreak)...])
            if !remainder.plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rest.insert(.paragraph(id: UUID(), inlines: remainder), at: 0)
            }
        } else if let newline = plain.firstIndex(of: "\n") {
            let remainder = plain[plain.index(after: newline)...]
            if !remainder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rest.insert(.paragraph(id: UUID(), inlines: InlineParser.parse(String(remainder), definitions: definitions)), at: 0)
            }
        }
        return .callout(id: UUID(), kind: kind, title: title, blocks: rest)
    }

    /// YAML front matter: `---` on the file's first line, key-value lines, and a closing `---` or `...`.
    /// A document that merely starts with a rule doesn't qualify: the lines between have to read as YAML.
    private func parseFrontMatter() -> MDBlock? {
        guard index == 0, lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return nil }
        guard let close = lines.indices.dropFirst().first(where: { ["---", "..."].contains(lines[$0].trimmingCharacters(in: .whitespaces)) }) else { return nil }
        let body = lines[1..<close]
        let yamlish = body.allSatisfy { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.isEmpty || t.hasPrefix("#") || t.hasPrefix("- ") || line.first == " " || line.first == "\t"
                || t.range(of: #"^[A-Za-z0-9_"'.-][^:]*:(\s|$)"#, options: .regularExpression) != nil
        }
        // It starts straight after the rule, with a key.
        guard yamlish, let top = body.first, top.range(of: #"^[A-Za-z0-9_"'.-][^:]*:(\s|$)"#, options: .regularExpression) != nil else { return nil }
        index = close + 1
        return .code(id: UUID(), language: MDBlock.frontMatter, text: body.joined(separator: "\n"))
    }

    /// A line of `=` or `-` under a paragraph makes it a heading, level 1 or 2.
    private func setextLevel(_ line: String) -> Int? {
        guard indent(of: line) < 4 else { return nil }
        let t = line.trimmingCharacters(in: .whitespaces)
        guard let mark = t.first, mark == "=" || mark == "-", t.allSatisfy({ $0 == mark }) else { return nil }
        return mark == "=" ? 1 : 2
    }

    /// Raw HTML, by CommonMark's rules for HTML blocks: from a line that opens with a tag to the next blank
    /// line, or, for a comment, script, style, pre or textarea, to the line that closes it.
    private func parseHTML() -> MDBlock? {
        guard let start = HTMLBlockStart(line: lines[index]) else { return nil }
        let first = index
        index += 1
        if let closing = start.closing {
            // The opening line may close it too.
            let opened = lines[first].lowercased()
            let rest = opened.range(of: start.opening).map { opened[$0.upperBound...] } ?? opened[...]
            if !rest.contains(closing) {
                while index < lines.count {
                    index += 1
                    if lines[index - 1].lowercased().contains(closing) { break }
                }
            }
        } else {
            // A blank line ends the block, except inside <details>: what it folds away, Markdown and all, is
            // one block with it, down to </details>. (CommonMark ends the block at the blank line and reads on
            // as Markdown, which leaves the folding nothing to hold.)
            if let end = foldingSectionEnd(from: first) {
                index = end
            } else {
                // One that's never closed would take the rest of the file with it: it ends at the blank line.
                index = first + 1
                while index < lines.count, !isBlank(lines[index]) { index += 1 }
            }
            while index > first + 1, isBlank(lines[index - 1]) { index -= 1 }
        }
        return .html(id: UUID(), source: lines[first..<index].joined(separator: "\n"))
    }

    /// Where the HTML that opens at line `first` ends: the first blank line once every `<details>` in it has
    /// been closed. Nil if one never is.
    ///
    /// Which `<details>` and `</details>` count is GitHub's reading, block by block (its renderer's answers
    /// to 60 cases are in the tests; ask it again before changing any of this):
    /// - A line of HTML, and the lines after it down to a blank line, are raw. Every tag on them counts,
    ///   backticks or not, except inside a comment, and a comment ends at its first `-->`.
    /// - Lines of text are a paragraph. Its code spans are read across its lines, and nothing in one counts;
    ///   nor does anything in a table's rows, whose cells shield it. Any other tag counts, wherever it stands.
    /// - What a tag is differs between the two: see `MarkdownParser.foldingTags`.
    /// - Nothing in a code sample counts: between fences, or indented four spaces on a line of its own.
    private func foldingSectionEnd(from first: Int) -> Int? {
        var open = 0
        var at = first
        /// Set while a comment that began on an earlier line of HTML is still open.
        var comment = false
        /// A line of raw HTML without what's inside its comments.
        func outsideComments(_ line: String) -> String {
            var rest = line[...]
            var kept = ""
            while true {
                if comment {
                    guard let end = rest.range(of: "-->") else { return kept }
                    rest = rest[end.upperBound...]
                    comment = false
                }
                guard let start = rest.range(of: "<!--") else { return kept + rest }
                kept += rest[..<start.lowerBound]
                rest = rest[start.upperBound...]
                comment = true
            }
        }
        /// Whether a line starts a block of HTML, by CommonMark's rule: a comment or a block's tag anywhere,
        /// any other tag only alone on its line and not in the middle of a paragraph.
        func startsHTML(_ line: String, inParagraph: Bool) -> Bool {
            guard let start = HTMLBlockStart(line: line) else { return false }
            if start.interruptsParagraph { return true }
            let tag = line.trimmingCharacters(in: .whitespaces)
            return !inParagraph && tag.hasSuffix(">") && !tag.dropFirst().dropLast().contains { $0 == "<" || $0 == ">" }
        }
        /// A paragraph's text as far as tags go: without the link definitions it starts with, its table rows,
        /// its code spans, or its comments.
        func prose(_ lines: [String]) -> String {
            let paragraph = Array(lines.drop(while: MarkdownParser.isLinkDefinition))
            var kept = paragraph
            // A table is a row with a bar in it over a row of dashes and bars, and every line after.
            if let rule = paragraph.indices.dropFirst().first(where: { index in
                let row = paragraph[index].trimmingCharacters(in: .whitespaces)
                return row.contains("-") && row.contains("|") && row.allSatisfy { "|-: ".contains($0) } && paragraph[index - 1].contains("|")
            }) {
                kept = Array(paragraph[..<(rule - 1)])
            }
            var rest = MarkdownParser.outsideCode(kept.joined(separator: "\n")[...])[...]
            var text = ""
            while let start = rest.range(of: "<!--"), let end = rest[start.upperBound...].range(of: "-->") {
                text += rest[..<start.lowerBound]
                rest = rest[end.upperBound...]
            }
            return text + rest
        }
        while at < lines.count {
            let line = lines[at]
            if comment {
                // Still inside a comment: nothing counts until it ends, blank lines or not; what's after it
                // on its last line is raw HTML again.
                open += MarkdownParser.foldingTags(outsideComments(line), raw: true)
                at += 1
            } else if isBlank(line) {
                if open <= 0 { break }
                at += 1
            } else if let fence = MarkdownParser.fence(line) {
                // A code sample, to the fence that closes it: the same character, at least as long, nothing after.
                at += 1
                while at < lines.count {
                    let close = MarkdownParser.fence(lines[at])
                    at += 1
                    if let close, close.mark == fence.mark, close.length >= fence.length, close.bare { break }
                }
            } else if indent(of: line) >= 4 {
                // Indented as code is, and not carrying on a paragraph (those are taken whole, below).
                at += 1
            } else if startsHTML(line, inParagraph: false) {
                while at < lines.count, comment || !isBlank(lines[at]) {
                    open += MarkdownParser.foldingTags(outsideComments(lines[at]), raw: true)
                    at += 1
                }
            } else {
                var paragraph = [line]
                at += 1
                while at < lines.count, !isBlank(lines[at]), MarkdownParser.fence(lines[at]) == nil, !startsHTML(lines[at], inParagraph: true) {
                    paragraph.append(lines[at])
                    at += 1
                }
                open += MarkdownParser.foldingTags(prose(paragraph), raw: false)
            }
        }
        return open > 0 ? nil : at
    }

    private func parseParagraph() -> MDBlock {
        // Link reference definitions open a paragraph, each line kept as written. They're a block of their own:
        // what follows them (a paragraph, a setext heading) is read as if they weren't there, as CommonMark reads it.
        var definitionLines: [MDInline] = []
        while index < lines.count, !isBlank(lines[index]), MarkdownParser.isLinkDefinition(lines[index]) {
            if !definitionLines.isEmpty { definitionLines.append(.hardBreak) }
            definitionLines.append(.definition(lines[index]))
            index += 1
        }
        if !definitionLines.isEmpty { return .paragraph(id: UUID(), inlines: definitionLines) }
        var acc = [lines[index]]
        index += 1
        while index < lines.count {
            let line = lines[index]
            if let level = setextLevel(line) {
                index += 1
                // As with `#` headings, the spaces around the text aren't part of it.
                let text = acc.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
                return .heading(id: UUID(), level: level, inlines: InlineParser.parse(text, definitions: definitions))
            }
            if isBlank(line) || isBlockStart(line, allowTable: true) { break }
            acc.append(line)
            index += 1
        }
        let inlines = InlineParser.parse(acc.joined(separator: "\n"), definitions: definitions)
        if inlines.count == 1, case .image(let alt, let url) = inlines[0] {
            return .image(id: UUID(), alt: alt, url: url)
        }
        return .paragraph(id: UUID(), inlines: inlines)
    }

    private func isBlockStart(_ line: String, allowTable: Bool) -> Bool {
        if isBlank(line) { return false }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") || trimmed.hasPrefix(">") { return true }
        if trimmed == "$$" || (trimmed.hasPrefix("$$") && trimmed.hasSuffix("$$") && trimmed.count > 4) { return true }
        if trimmed.hasPrefix("#") {
            var level = 0
            for ch in trimmed {
                if ch == "#" { level += 1 } else { break }
            }
            if (1...6).contains(level) {
                let after = trimmed.dropFirst(level)
                if after.first == " " || after.isEmpty { return true }
            }
        }
        if listMarker(line) != nil { return true }
        if parseRuleLine(trimmed) { return true }
        if HTMLBlockStart(line: line)?.interruptsParagraph == true { return true }
        if allowTable, index + 1 < lines.count, line.contains("|"), separatorAligns(lines[index + 1]) != nil {
            return true
        }
        return false
    }

    private func parseRuleLine(_ trimmed: String) -> Bool {
        guard trimmed.count >= 3 else { return false }
        let chars = Set(trimmed.filter { !$0.isWhitespace })
        guard chars.count == 1, let mark = chars.first, "-*_".contains(mark) else { return false }
        return trimmed.filter { !$0.isWhitespace }.count >= 3
    }
}

enum InlineParser {
    /// `definitions`: link reference definitions' addresses by `MarkdownParser.referenceKey`. A reference to a
    /// label that isn't among them is text, as in CommonMark.
    static func parse(_ text: String, definitions: [String: String] = [:]) -> [MDInline] {
        parseRun(Substring(text), definitions: definitions)
    }

    private static func parseRun(_ input: Substring, bare: Bool = true, definitions: [String: String]) -> [MDInline] {
        var s = input
        var output: [MDInline] = []
        var buffer = ""
        func flush() {
            guard !buffer.isEmpty else { return }
            output.append(contentsOf: autolink(buffer))
            buffer = ""
        }
        while !s.isEmpty {
            if s.first == "\\", s.dropFirst().first != nil {
                let next = s[s.index(after: s.startIndex)]
                buffer.append(next)
                s = s.dropFirst(2)
                continue
            }
            if s.first == "`" {
                if let (code, rest) = span(s, mark: "`") {
                    flush()
                    output.append(.code(code))
                    s = rest
                    continue
                }
                // A run of backticks with no closing run the same length is plain text, all of it.
                let run = s.prefix { $0 == "`" }
                buffer.append(contentsOf: run)
                s = s.dropFirst(run.count)
                continue
            }
            if s.hasPrefix("![") {
                if let (alt, url, rest) = linkBody(s.dropFirst()) {
                    flush()
                    output.append(.image(alt: alt, url: url))
                    s = rest
                    continue
                }
                // A picture by reference isn't drawn yet; it's kept as written, so an edit beside it can't undo it.
                if let (alt, label, rest) = reference(s.dropFirst()), label != nil || definitions[MarkdownParser.referenceKey(alt)] != nil {
                    flush()
                    output.append(.verbatim(String(s[..<rest.startIndex])))
                    s = rest
                    continue
                }
            }
            // `[^label]`, a footnote; `[^label]:` opening a paragraph is the footnote's definition. A label has no
            // spaces or brackets, as on GitHub.
            if s.hasPrefix("[^"), let close = s.firstIndex(of: "]") {
                let label = s[s.index(s.startIndex, offsetBy: 2)..<close]
                if !label.isEmpty, !label.contains(where: { $0.isWhitespace || $0 == "[" || $0 == "^" }) {
                    var rest = s[s.index(after: close)...]
                    let definition = s.startIndex == input.startIndex && buffer.isEmpty && output.isEmpty && rest.first == ":"
                    if definition { rest = rest.dropFirst() }
                    flush()
                    output.append(.footnote(label: String(label), definition: definition))
                    s = rest
                    continue
                }
            }
            if s.first == "[" {
                if let (label, url, rest) = linkBody(s) {
                    flush()
                    output.append(.link(text: parseRun(Substring(label), bare: false, definitions: definitions), url: url))
                    s = rest
                    continue
                }
                if let (text, label, rest) = reference(s) {
                    let source = String(s[..<rest.startIndex])
                    if let url = definitions[MarkdownParser.referenceKey(words: text, label: label)] {
                        flush()
                        let words = parseRun(Substring(text), bare: false, definitions: definitions)
                        // A link inside a link's words isn't one link, and a link with no words has nothing on the
                        // page to carry it: both are kept as written rather than split in two or lost.
                        if words.isEmpty || holdsLink(words) {
                            output.append(.verbatim(source))
                        } else {
                            let reference = MDInline.reference(text: words, label: label, url: url)
                            output.append(MarkdownSerializer.serializeInlines([reference]) == source ? reference : .reference(text: words, label: label, url: url, written: source))
                        }
                        s = rest
                        continue
                    }
                    if bare, label == nil, !buffer.hasSuffix("!"), let wiki = WikiLink(source) {
                        flush()
                        output.append(.wiki(wiki))
                        s = rest
                        continue
                    }
                    flush()
                    // `[text][label]` with a label nothing here defines (or that's defined in a way Hashbrown doesn't
                    // read) is kept as written, so an edit beside it can't turn it into escaped brackets.
                    if label != nil {
                        output.append(.verbatim(source))
                        s = rest
                        continue
                    }
                    // `[text]` may name a definition Hashbrown doesn't read (its address on the next line, say): its
                    // brackets are kept as written, and its text is read once, here, and used as read, so brackets
                    // nested inside it are each read once. Text that wouldn't be saved back as written is kept whole.
                    var words = parseRun(Substring(text), bare: false, definitions: definitions)
                    guard MarkdownSerializer.serializeInlines(words) == text else {
                        output.append(.verbatim(source))
                        s = rest
                        continue
                    }
                    output.append(.verbatim("["))
                    if case .text(let last)? = words.last {
                        words.removeLast()
                        buffer = last
                    }
                    output.append(contentsOf: words)
                    buffer.append("]")
                    s = rest
                    continue
                }
                // A bracket that opens nothing Hashbrown reads may open something it doesn't: a `[text]` whose
                // definition has its address on the next line, a link whose words go over a line. It's kept as
                // written, and what follows it is read as usual.
                flush()
                output.append(.verbatim("["))
                s = s.dropFirst()
                continue
            }
            if s.first == "<" {
                if let (raw, rest) = angle(s) {
                    flush()
                    if raw.contains("@"), !raw.contains("://") {
                        output.append(.link(text: [.text(raw)], url: "mailto:\(raw)"))
                    } else {
                        output.append(.link(text: [.text(raw)], url: raw))
                    }
                    s = rest
                    continue
                }
                if let (tag, rest) = htmlTag(s) {
                    flush()
                    output.append(.html(tag))
                    s = rest
                    continue
                }
            }
            if s.first == "$" {
                if let (latex, rest) = math(s) {
                    flush()
                    output.append(.math(latex))
                    s = rest
                    continue
                }
            }
            if s.hasPrefix("~~") {
                if let (inner, rest) = wrapped(s, marker: "~~") {
                    flush()
                    output.append(.strike(parseRun(inner, definitions: definitions)))
                    s = rest
                    continue
                }
            }
            if s.first == "_", let previous = buffer.last, previous.isLetter || previous.isNumber {
                while s.first == "_" { buffer.append(s.removeFirst()) }
                continue
            }
            if s.hasPrefix("***") || s.hasPrefix("___") {
                let marker = String(s.prefix(3))
                if let (inner, rest) = wrapped(s, marker: marker) {
                    flush()
                    output.append(.strong([.emphasis(parseRun(inner, definitions: definitions))]))
                    s = rest
                    continue
                }
            }
            if s.hasPrefix("**") || s.hasPrefix("__") {
                let marker = String(s.prefix(2))
                if let (inner, rest) = wrapped(s, marker: marker) {
                    flush()
                    output.append(.strong(parseRun(inner, definitions: definitions)))
                    s = rest
                    continue
                }
            }
            if s.first == "*" || s.first == "_" {
                let marker = String(s.prefix(1))
                if let (inner, rest) = wrapped(s, marker: marker) {
                    flush()
                    output.append(.emphasis(parseRun(inner, definitions: definitions)))
                    s = rest
                    continue
                }
            }
            if s.first == "\n" {
                flush()
                output.append(.hardBreak)
                s = s.dropFirst()
                continue
            }
            // Bare links start a word, as in GFM. Trying one inside every word was quadratic on long runs.
            if bare, !(buffer.last?.isLetter ?? false || buffer.last?.isNumber ?? false), let (url, rest) = bareURL(s) {
                flush()
                let href: String
                if url.lowercased().hasPrefix("www.") {
                    href = "https://\(url)"
                } else if url.contains("@"), !url.contains("://") {
                    href = "mailto:\(url)"
                } else {
                    href = url
                }
                output.append(.link(text: [.text(url)], url: href))
                s = rest
                continue
            }
            buffer.append(s.removeFirst())
        }
        flush()
        return output
    }

    /// Whether inlines hold a link or a link by reference, inside emphasis too.
    private static func holdsLink(_ inlines: [MDInline]) -> Bool {
        inlines.contains { inline in
            switch inline {
            case .link, .reference, .wiki: return true
            case .emphasis(let inner), .strong(let inner), .strike(let inner): return holdsLink(inner)
            default: return false
            }
        }
    }

    /// A code span: an opening run of backticks, then the first run of exactly the same length. As in
    /// CommonMark, one space is taken off each end when both ends have one, so code can start with a backtick.
    private static func span(_ s: Substring, mark: Character) -> (String, Substring)? {
        let count = s.prefix { $0 == mark }.count
        guard count > 0 else { return nil }
        let body = s.dropFirst(count)
        var j = body.startIndex
        while j < body.endIndex {
            guard body[j] == mark else {
                j = body.index(after: j)
                continue
            }
            let run = body[j...].prefix { $0 == mark }
            if run.count == count {
                var code = String(body[body.startIndex..<j])
                if code.count >= 2, code.first == " ", code.last == " ", code.contains(where: { $0 != " " }) {
                    code = String(code.dropFirst().dropLast())
                }
                return (code, body[run.endIndex...])
            }
            j = run.endIndex
        }
        return nil
    }

    private static func wrapped(_ s: Substring, marker: String) -> (Substring, Substring)? {
        guard s.hasPrefix(marker) else { return nil }
        let after = s.dropFirst(marker.count)
        guard !after.isEmpty, after.first != " ", after.first != "\n" else { return nil }
        var i = after.startIndex
        while i < after.endIndex {
            // An escaped character and a code span can't hold the closing marker.
            if after[i] == "\\" {
                i = after.index(i, offsetBy: 2, limitedBy: after.endIndex) ?? after.endIndex
                continue
            }
            if after[i] == "`", let (_, rest) = span(after[i...], mark: "`") {
                i = rest.startIndex
                continue
            }
            if after[i...].hasPrefix(marker) {
                let inner = after[after.startIndex..<i]
                // After a space it isn't a closer (`2 * 3`), but one may come later.
                if inner.isEmpty || inner.last?.isWhitespace == true {
                    i = after.index(after: i)
                    continue
                }
                let rest = after[after.index(i, offsetBy: marker.count)...]
                // snake_case: an underscore with a letter right after it doesn't close.
                if marker.first == "_", let next = rest.first, next.isLetter || next.isNumber {
                    i = after.index(after: i)
                    continue
                }
                return (inner, rest)
            }
            i = after.index(after: i)
        }
        return nil
    }

    /// `[text]` with its brackets paired, so the text can hold an image (`[![alt](thumb)](full)`), and what follows.
    /// A code span binds tighter than brackets, as in CommonMark: a `]` inside one doesn't close.
    private static func bracketed(_ s: Substring) -> (String, Substring)? {
        guard s.first == "[" else { return nil }
        var i = s.index(after: s.startIndex)
        var label = ""
        var open = 0
        while i < s.endIndex {
            if s[i] == "`", let (_, rest) = span(s[i...], mark: "`") {
                let code = s[i..<rest.startIndex]
                if code.contains("\n") { return nil }
                label.append(contentsOf: code)
                i = rest.startIndex
                continue
            }
            if s[i] == "]" {
                if open == 0 { return (label, s[s.index(after: i)...]) }
                open -= 1
            } else if s[i] == "[" {
                open += 1
            }
            if s[i] == "\n" { return nil }
            label.append(s[i])
            i = s.index(after: i)
        }
        return nil
    }

    private static func linkBody(_ s: Substring) -> (String, String, Substring)? {
        guard let (label, after) = bracketed(s), after.first == "(" else { return nil }
        let body = after.dropFirst()
        if body.first == "<", let end = MarkdownParser.linkTail(after.utf8) {
            let address = body.dropFirst().prefix { $0 != ">" }
            return (label, String(address), after[end...])
        }
        var j = body.startIndex
        var url = "", open = 0, inAddress = true
        // As GitHub reads it: an address holds brackets of its own, `Swift_(language)`, as long as they pair up.
        while j < after.endIndex, after[j] != ")" || open > 0, after[j] != "\n" {
            switch after[j] {
            case "(" where inAddress: open += 1
            case ")": open -= 1
            case " ": inAddress = false; open = 0
            default: break
            }
            url.append(after[j])
            j = after.index(after: j)
        }
        guard j < after.endIndex, after[j] == ")" else { return nil }
        let dest = url.split(separator: " ", maxSplits: 1).first.map(String.init) ?? url
        return (label, dest, after[after.index(after: j)...])
    }

    /// `[text][label]`, `[text][]` (label "") or `[text]` (no label): a link by a definition's label.
    private static func reference(_ s: Substring) -> (text: String, label: String?, rest: Substring)? {
        guard let (text, after) = bracketed(s) else { return nil }
        if after.first == "[", let (label, rest) = bracketed(after), !label.contains("[") { return (text, label, rest) }
        return (text, nil, after)
    }

    /// One raw HTML tag, by CommonMark's rule for HTML in text: `<name attributes>`, `</name>`, or a comment.
    /// Only names HTML has: `Array<String>` and `<T>` in a sentence are text, not tags to hide. The names
    /// GitHub filters out (script, style and the rest) stay text too.
    static func htmlTag(_ s: Substring) -> (String, Substring)? {
        guard s.first == "<" else { return nil }
        if s.hasPrefix(MarkdownComments.lineStartShield) {
            let afterShield = s.dropFirst(MarkdownComments.lineStartShield.count)
            if (afterShield.hasPrefix("<!--c:") || afterShield.hasPrefix("<!--/c:")),
               let end = afterShield.range(of: "-->") {
                let candidate = String(s[..<end.upperBound])
                if !candidate.contains("\n") && !candidate.contains("\r"),
                   MarkdownComments.parseMarker(candidate) != nil {
                    return (candidate, s[end.upperBound...])
                }
            }
        }
        if s.hasPrefix("<!--") {
            guard let end = s.range(of: "-->") else { return nil }
            return (String(s[..<end.upperBound]), s[end.upperBound...])
        }
        var i = s.index(after: s.startIndex)
        if i < s.endIndex, s[i] == "/" { i = s.index(after: i) }
        let start = i
        while i < s.endIndex, s[i].isASCII, s[i].isLetter || s[i].isNumber { i = s.index(after: i) }
        guard HTMLSafe.inText.contains(s[start..<i].lowercased()), i < s.endIndex, s[i] == ">" || s[i] == "/" || s[i].isWhitespace else { return nil }
        var quote: Character?
        while i < s.endIndex {
            let character = s[i]
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character == ">" {
                let end = s.index(after: i)
                return (String(s[..<end]), s[end...])
            } else if character == "<" {
                return nil
            }
            i = s.index(after: i)
        }
        return nil
    }

    private static func angle(_ s: Substring) -> (String, Substring)? {
        guard s.first == "<" else { return nil }
        var i = s.index(after: s.startIndex)
        var raw = ""
        while i < s.endIndex, s[i] != ">" && s[i] != "\n" && s[i] != " " {
            raw.append(s[i])
            i = s.index(after: i)
        }
        guard i < s.endIndex, s[i] == ">", raw.contains(".") || raw.contains("@") else { return nil }
        return (raw, s[s.index(after: i)...])
    }

    private static func math(_ s: Substring) -> (String, Substring)? {
        guard s.first == "$", !s.hasPrefix("$$") else { return nil }
        let after = s.dropFirst()
        guard let next = after.first, next != " ", next != "\n", next != "$" else { return nil }
        var i = after.startIndex
        var body = ""
        while i < after.endIndex {
            if after[i] == "\n" { return nil }
            if after[i] == "$" {
                if !body.reversed().prefix(while: { $0 == "\\" }).count.isMultiple(of: 2) {
                    body.append("$")
                    i = after.index(after: i)
                    continue
                }
                let rest = after[after.index(after: i)...]
                if body.isEmpty { return nil }
                if rest.first?.isNumber == true { return nil }
                if next.isNumber, body.contains(where: \.isWhitespace), !body.contains(where: { "+-*/^=\\".contains($0) }) { return nil }
                return (body, rest)
            }
            body.append(after[i])
            i = after.index(after: i)
        }
        return nil
    }

    private static func bareURL(_ s: Substring) -> (String, Substring)? {
        let prefixes = ["https://", "http://", "www."]
        guard let prefix = prefixes.first(where: { s.hasPrefix($0) }) else {
            return bareEmail(s)
        }
        var i = s.startIndex
        var raw = ""
        while i < s.endIndex {
            let ch = s[i]
            if ch.isWhitespace || ch == "<" || ch == ">" || ch == ")" { break }
            raw.append(ch)
            i = s.index(after: i)
        }
        while raw.last == "." || raw.last == "," || raw.last == ";" { raw.removeLast() }
        guard raw.count > prefix.count else { return nil }
        return (raw, s[s.index(s.startIndex, offsetBy: raw.count)...])
    }

    private static func bareEmail(_ s: Substring) -> (String, Substring)? {
        // Only the word under the cursor can be an address; scanning the rest of the paragraph for "@"
        // at every character made long paragraphs quadratic.
        guard let at = s.firstIndex(where: { !($0.isLetter || $0.isNumber || "._+-".contains($0)) }), s[at] == "@" else { return nil }
        let local = s[s.startIndex..<at]
        guard !local.isEmpty else { return nil }
        var i = s.index(after: at)
        var domain = ""
        while i < s.endIndex {
            let ch = s[i]
            if ch.isLetter || ch.isNumber || ch == "-" || (ch == "." && s.index(after: i) < s.endIndex && s[s.index(after: i)].isLetter) {
                domain.append(ch)
                i = s.index(after: i)
            } else { break }
        }
        guard domain.contains("."), !domain.hasPrefix("."), !domain.hasSuffix(".") else { return nil }
        let raw = String(local) + "@" + domain
        return (raw, s[i...])
    }

    private static func autolink(_ text: String) -> [MDInline] {
        [.text(text)]
    }
}

public enum MarkdownDump {
    public static func structure(_ blocks: [MDBlock]) -> String {
        blocks.map { dump($0, depth: 0) }.joined(separator: "\n")
    }

    private static func dump(_ block: MDBlock, depth: Int) -> String {
        let pad = String(repeating: "  ", count: depth)
        switch block {
        case .heading(_, let level, let inlines):
            return "\(pad)h\(level): \(inlineDump(inlines))"
        case .paragraph(_, let inlines):
            return "\(pad)p: \(inlineDump(inlines))"
        case .list(_, let ordered, let start, let items):
            let head = "\(pad)\(ordered ? "ol\(start)" : "ul"):"
            let body = items.map { item -> String in
                let mark = item.checked == nil ? "-" : (item.checked! ? "[x]" : "[ ]")
                let line = "\(pad)  \(mark) \(inlineDump(item.inlines))"
                let kids = item.children.map { dump($0, depth: depth + 2) }.joined(separator: "\n")
                return kids.isEmpty ? line : line + "\n" + kids
            }.joined(separator: "\n")
            return head + "\n" + body
        case .quote(_, let blocks):
            return "\(pad)quote:\n" + blocks.map { dump($0, depth: depth + 1) }.joined(separator: "\n")
        case .callout(_, let kind, let title, let blocks):
            let body = blocks.map { dump($0, depth: depth + 1) }.joined(separator: "\n")
            return body.isEmpty ? "\(pad)callout.\(kind.rawValue): \(title)" : "\(pad)callout.\(kind.rawValue): \(title)\n" + body
        case .code(_, let language, let text):
            return "\(pad)code.\(language ?? ""): \(text.replacingOccurrences(of: "\n", with: "\\n"))"
        case .table(_, _, let header, let rows):
            let h = header.map(\.plain).joined(separator: " | ")
            let r = rows.map { $0.map(\.plain).joined(separator: " | ") }.joined(separator: " ; ")
            return "\(pad)table: \(h) || \(r)"
        case .image(_, let alt, let url):
            return "\(pad)image: \(alt) \(url)"
        case .math(_, let latex):
            return "\(pad)math: \(latex.replacingOccurrences(of: "\n", with: " "))"
        case .rule:
            return "\(pad)rule"
        case .html(_, let source):
            return "\(pad)html: \(source.replacingOccurrences(of: "\n", with: "\\n"))"
        }
    }

    private static func inlineDump(_ inlines: [MDInline]) -> String {
        inlines.map(one).joined()
    }

    private static func one(_ inline: MDInline) -> String {
        switch inline {
        case .text(let s): return s
        case .softBreak, .hardBreak: return "\n"
        case .code(let s): return "`\(s)`"
        case .emphasis(let i): return "*" + inlineDump(i) + "*"
        case .strong(let i):
            if i.count == 1, case .emphasis(let inner) = i[0] {
                return "***" + inlineDump(inner) + "***"
            }
            return "**" + inlineDump(i) + "**"
        case .strike(let i): return "~~" + inlineDump(i) + "~~"
        case .link(let t, let url): return "[" + inlineDump(t) + "](\(url))"
        case .wiki(let link): return link.source
        case .reference(let t, let label, _, _): return "[" + inlineDump(t) + "]" + (label.map { "[\($0)]" } ?? "")
        case .definition(let raw), .verbatim(let raw): return raw
        case .image(let alt, let url): return "![\(alt)](\(url))"
        case .math(let s): return "$\(s)$"
        case .html(let raw): return raw
        case .footnote(let label, let definition): return "[^\(label)]" + (definition ? ":" : "")
        }
    }
}
