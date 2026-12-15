import Foundation

/// Word count, character count and reading time for a page or a selection.
public struct DocumentStats: Equatable, Sendable {
    public var words: Int
    /// Visible characters, spaces included, without line breaks or layout placeholders.
    public var characters: Int
    /// Visible characters excluding all whitespace.
    public var charactersWithoutSpaces: Int

    public static let zero = DocumentStats(words: 0, characters: 0, charactersWithoutSpaces: 0)
    /// Average silent reading pace used for reading time estimates.
    public static let wordsPerMinute = 200

    public init(words: Int = 0, characters: Int = 0, charactersWithoutSpaces: Int = 0) {
        self.words = words
        self.characters = characters
        self.charactersWithoutSpaces = charactersWithoutSpaces
    }

    public static func + (lhs: DocumentStats, rhs: DocumentStats) -> DocumentStats {
        DocumentStats(
            words: lhs.words + rhs.words,
            characters: lhs.characters + rhs.characters,
            charactersWithoutSpaces: lhs.charactersWithoutSpaces + rhs.charactersWithoutSpaces
        )
    }

    public static func += (lhs: inout DocumentStats, rhs: DocumentStats) {
        lhs = lhs + rhs
    }

    /// Short reading time label: "0 min", "< 1 min", "1 min", "5 min", "1 hr", "1 hr 15 min".
    public var readingTime: String {
        Self.formatReadingTime(words: words, wordsPerMinute: Self.wordsPerMinute)
    }

    public static func formatReadingTime(words: Int, wordsPerMinute: Int = wordsPerMinute) -> String {
        guard words > 0, wordsPerMinute > 0 else { return "0 min" }
        guard words >= wordsPerMinute else { return "< 1 min" }
        let minutes = max(1, Int((Double(words) / Double(wordsPerMinute)).rounded()))
        let hours = minutes / 60
        let remainder = minutes % 60
        if hours == 0 { return "\(minutes) min" }
        if remainder == 0 { return "\(hours) hr" }
        return "\(hours) hr \(remainder) min"
    }

    /// Compact summary for the floating pill and command palette.
    public func pillText(selection: DocumentStats? = nil) -> String {
        let unit = words == 1 ? "word" : "words"
        if let selection {
            if selection.words > 0 {
                return "\(selection.words.formatted()) of \(words.formatted()) \(unit) · \(selection.readingTime)"
            }
            if selection.characters > 0 {
                let charUnit = selection.characters == 1 ? "character" : "characters"
                return "\(selection.characters.formatted()) \(charUnit)"
            }
            return "0 of \(words.formatted()) \(unit)"
        }
        if words == 0 { return "0 words" }
        return "\(words.formatted()) \(unit) · \(readingTime)"
    }

    /// Spoken summary for VoiceOver and tooltips.
    public func summary(selection: DocumentStats? = nil) -> String {
        func describe(_ stats: DocumentStats) -> String {
            let wordLabel = stats.words == 1 ? "1 word" : "\(stats.words.formatted()) words"
            let charLabel = stats.characters == 1 ? "1 character" : "\(stats.characters.formatted()) characters"
            let timeLabel = stats.readingTime == "< 1 min" ? "less than 1 min read" : "\(stats.readingTime) read"
            return "\(wordLabel), \(charLabel), \(timeLabel)"
        }
        if let selection {
            return "Selection: \(describe(selection)). Page: \(describe(self))"
        }
        return describe(self)
    }

    /// A piece of a page selection, so the app can map an `NSTextStorage` range onto Core's counting rules.
    public enum Segment: Equatable, Sendable {
        /// Visible text on the page. Consecutive `.text` segments are joined without inserting a word break,
        /// so inline formatting or hidden inline tags (`un<b>be</b>lievable`) stay one word.
        case text(String)
        /// A non-character boundary (block break, `<br>`, list marker, inline image, footnote) that separates
        /// words on either side without adding to the character count.
        case boundary
        /// A whole block embedded as a view (table, callout, diagram, HTML block, display math).
        case block(MDBlock)
    }

    /// Counts words and visible characters in a plain text string.
    /// Line breaks (`\n`, `\r`) and invisible layout placeholders (`\u{FFFC}`, `\u{200B}`) separate words
    /// without counting as visible characters.
    public static func count(text: String) -> DocumentStats {
        guard !text.isEmpty else { return .zero }
        var words = 0
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            words += 1
        }
        var characters = 0
        var withoutSpaces = 0
        for character in text {
            if character.isNewline || character == "\u{FFFC}" || character == "\u{200B}" { continue }
            characters += 1
            if !character.isWhitespace { withoutSpaces += 1 }
        }
        return DocumentStats(words: words, characters: characters, charactersWithoutSpaces: withoutSpaces)
    }

    /// Counts a sequence of page segments from a selection.
    public static func count(segments: [Segment]) -> DocumentStats {
        var total = DocumentStats.zero
        var buffer = ""
        func flush() {
            guard !buffer.isEmpty else { return }
            total += count(text: buffer)
            buffer.removeAll(keepingCapacity: true)
        }
        for segment in segments {
            switch segment {
            case .text(let piece):
                buffer += piece
            case .boundary:
                flush()
            case .block(let block):
                flush()
                total += count(block: block)
            }
        }
        flush()
        return total
    }

    /// Counts every block in a parsed Markdown document, including views (tables, callouts, diagrams, HTML).
    public static func count(document: MDDocument) -> DocumentStats {
        count(blocks: document.blocks)
    }

    /// Parses and counts a Markdown string.
    public static func count(markdown: String) -> DocumentStats {
        count(blocks: MarkdownParser.parse(markdown))
    }

    public static func count(blocks: [MDBlock]) -> DocumentStats {
        blocks.reduce(.zero) { $0 + count(block: $1) }
    }

    public static func count(block: MDBlock) -> DocumentStats {
        switch block {
        case .heading(_, _, let inlines), .paragraph(_, let inlines):
            return count(inlines: inlines)
        case .list(_, _, _, let items):
            return items.reduce(.zero) { partial, item in
                partial + count(inlines: item.inlines) + count(blocks: item.children)
            }
        case .quote(_, let inner):
            return count(blocks: inner)
        case .callout(_, _, let title, let inner):
            return count(text: title) + count(blocks: inner)
        case .code(_, let language, let text):
            if language?.lowercased() == "mermaid" {
                return count(diagram: text)
            }
            return count(text: text)
        case .table(_, _, let header, let rows):
            var total = DocumentStats.zero
            for cell in header { total += count(inlines: cell.inlines) }
            for row in rows {
                for cell in row { total += count(inlines: cell.inlines) }
            }
            return total
        case .math(_, let latex):
            return count(text: latex)
        case .html(_, let source):
            if MarkdownComments.isCommentsBlock(source) { return .zero }
            return count(html: source)
        case .image, .rule:
            return .zero
        }
    }

    /// Counts visible text of inline Markdown elements, omitting inline HTML tag characters, link URLs,
    /// and footnote labels while preserving `<br>` and `<img>` word boundaries.
    public static func count(inlines: [MDInline]) -> DocumentStats {
        count(text: inlineText(inlines))
    }

    /// Counts visible text drawn by a Mermaid diagram: node, edge, actor, message, title and slice labels.
    /// Diagrams Hashbrown cannot draw display their source, so their source is counted instead.
    public static func count(diagram source: String) -> DocumentStats {
        let diagram = MermaidDiagram.parse(source)
        guard diagram.kind.drawable else { return count(text: source) }
        var total = DocumentStats.zero
        switch diagram.kind {
        case .flow(_, let nodes, let edges), .state(_, let nodes, let edges), .classes(_, let nodes, let edges):
            for node in nodes { total += count(text: node.label) }
            for edge in edges { if let label = edge.label { total += count(text: label) } }
        case .gantt(let title, let tasks):
            for label in MermaidDiagram.scheduleLabels(title, tasks) { total += count(text: label) }
        case .sequence(let actors, let messages):
            for actor in actors { total += count(text: actor) }
            for message in messages { total += count(text: message.text) }
        case .pie(let title, let slices):
            if let title { total += count(text: title) }
            for slice in slices { total += count(text: slice.label) }
        case .unsupported:
            return count(text: source)
        }
        return total
    }

    /// Counts visible text in an HTML block or document as Hashbrown parses and renders it.
    public static func count(html source: String) -> DocumentStats {
        count(htmlFlow: HTMLContent.flow(source))
    }

    public static func count(htmlFlow flow: [HTMLFlow]) -> DocumentStats {
        var total = DocumentStats.zero
        for item in flow {
            switch item {
            case .text(let runs, _, _):
                total += count(text: runs.map(\.text).joined())
            case .pictures, .rule:
                break
            case .table(let rows, _):
                for row in rows {
                    for cell in row { total += count(htmlFlow: cell.flow) }
                }
            case .details(let summary, let body, _):
                total += count(text: summary.map(\.text).joined()) + count(htmlFlow: body)
            case .list(let items, _):
                for item in items { total += count(htmlFlow: item) }
            case .quote(let inner):
                total += count(htmlFlow: inner)
            case .code(let text):
                total += count(text: text)
            }
        }
        return total
    }

    /// Flattens inline Markdown to the visible text shown on the page, using `\n` or `\u{FFFC}` where
    /// line breaks or embedded items separate adjacent words without adding characters.
    private static func inlineText(_ inlines: [MDInline]) -> String {
        var out = ""
        func visit(_ list: [MDInline]) {
            for inline in list {
                switch inline {
                case .text(let s), .code(let s), .math(let s), .verbatim(let s):
                    out += s
                case .softBreak, .hardBreak:
                    out += "\n"
                case .emphasis(let inner), .strong(let inner), .strike(let inner):
                    visit(inner)
                case .link(let text, _), .reference(let text, _, _, _):
                    visit(text)
                case .wiki(let link): out += link.words
                case .definition:
                    break
                case .image(let alt, _):
                    out += alt.isEmpty ? "\u{FFFC}" : alt
                case .footnote:
                    out += "\u{FFFC}"
                case .html(let raw):
                    guard let tag = InlineTag(raw) else {
                        out += raw
                        continue
                    }
                    if tag.name == "br" {
                        out += "\n"
                    } else if tag.name == "img" {
                        out += "\u{FFFC}"
                    }
                }
            }
        }
        visit(inlines)
        return out
    }
}
