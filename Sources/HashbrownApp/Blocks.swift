import AppKit
import UniformTypeIdentifiers

/// What a block of text can be: chosen from the Format menu or the edit bar, or by typing its Markdown marker.
enum BlockStyle: Equatable {
    case paragraph, heading(Int), bullets, numbers, tasks, quote, code

    /// The style a marker typed at the start of a line stands for: `#`, `-`, `1.`, `[]`, `>`.
    init?(marker: String) {
        switch marker {
        case "-", "*", "+": self = .bullets
        case "[]", "[ ]": self = .tasks
        case ">": self = .quote
        default:
            if (1...6).contains(marker.count), marker.allSatisfy({ $0 == "#" }) {
                self = .heading(marker.count)
            } else if (2...4).contains(marker.count), marker.last == "." || marker.last == ")", marker.dropLast().allSatisfy(\.isNumber) {
                self = .numbers
            } else {
                return nil
            }
        }
    }

    var title: String {
        switch self {
        case .paragraph: "Paragraph"
        case .heading(let level): "Heading \(level)"
        case .bullets: "Bulleted List"
        case .numbers: "Numbered List"
        case .tasks: "Task List"
        case .quote: "Quote"
        case .code: "Code Block"
        }
    }
}

/// A block the Insert menu adds under the caret's block.
enum Insertable: String, CaseIterable, Identifiable {
    case image, table, contents, code, diagram, math, divider, note, tip, important, warning, caution
    case html, centered, folding

    var id: String { rawValue }

    var title: String {
        switch self {
        case .image: "Image…"
        case .table: "Table"
        case .contents: "Table of Contents"
        case .code: "Code Block"
        case .diagram: "Diagram"
        case .math: "Formula"
        case .divider: "Divider"
        case .note, .tip, .important, .warning, .caution: rawValue.capitalized + " Callout"
        case .html: "HTML"
        case .centered: "Centered Text"
        case .folding: "Folding Section"
        }
    }

    var symbol: String {
        switch self {
        case .image: "photo"
        case .table: "tablecells"
        case .contents: "list.bullet.indent"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .diagram: "point.3.connected.trianglepath.dotted"
        case .math: "function"
        case .divider: "minus"
        case .note: "info.circle"
        case .tip: "lightbulb"
        case .important: "exclamationmark.bubble"
        case .warning: "exclamationmark.triangle"
        case .caution: "exclamationmark.octagon"
        case .html: "chevron.left.slash.chevron.right"
        case .centered: "text.aligncenter"
        case .folding: "chevron.down.square"
        }
    }

    /// What Markdown has no way to say, written as HTML: the source inserted, and the part of it to type
    /// over first, selected when its editor opens.
    var template: (source: String, placeholder: String)? {
        switch self {
        case .html: ("<p>\n  HTML here\n</p>", "HTML here")
        case .centered: ("<p align=\"center\">Centered text</p>", "Centered text")
        case .folding: ("<details>\n<summary>Title</summary>\n\nWhat's folded away. Markdown works here.\n\n</details>", "Title")
        default: nil
        }
    }

    /// Callouts and HTML sit in submenus of their own.
    static let blocks: [Insertable] = [.image, .table, .contents, .code, .diagram, .math, .divider]
    static let callouts: [Insertable] = [.note, .tip, .important, .warning, .caution]
    static let htmlBlocks: [Insertable] = [.html, .centered, .folding]
}

extension PageController {
    private func isBreak(_ index: Int, in storage: NSTextStorage) -> Bool {
        index >= 0 && index < storage.length && (storage.attribute(HBKey.sep, at: index, effectiveRange: nil) as? Bool) == true
    }

    /// Whether the caret is on a line with nothing on it yet.
    private func onEmptyLine(_ at: Int, in storage: NSTextStorage) -> Bool {
        (at >= storage.length || isBreak(at, in: storage)) && (at == 0 || isBreak(at - 1, in: storage))
    }

    var caretOnEmptyLine: Bool {
        guard let textView, let storage = textView.textStorage, textView.selectedRange().length == 0 else { return false }
        return onEmptyLine(textView.selectedRange().location, in: storage)
    }

    private func block(_ id: String) -> MDBlock? {
        document.blocks.first { $0.id.uuidString == id }
    }

    /// The top-level blocks the selection reaches, in order.
    private func touched(_ selection: NSRange) -> [(id: String, range: NSRange)] {
        let end = selection.length > 0 ? NSMaxRange(selection) - 1 : selection.location
        return shown.order.filter { NSMaxRange($0.range) >= selection.location && $0.range.location <= end }
    }

    /// Shows `blocks` in place of `range`, as one edit: it's saved, and undone, like typing. The range ends
    /// before a block break, which then closes the last of them. Returns where they landed.
    @discardableResult
    private func put(_ blocks: [MDBlock], in range: NSRange, afterBreak: Bool = false) -> NSRange? {
        guard editing, let textView, let storage = textView.textStorage else { return nil }
        // A table or picture is a view on the page; its block is what gets saved for it.
        for block in blocks { archive[block.id.uuidString] = block }
        let body = PageRenderer.blocks(blocks, theme: theme, zoom: zoom, baseURL: baseURL, widgets: widgets)
        if body.length > 0 { body.deleteCharacters(in: NSRange(location: body.length - 1, length: 1)) }
        let piece = NSMutableAttributedString()
        if afterBreak { piece.append(PageRenderer.separator(theme: theme, zoom: zoom)) }
        piece.append(body)
        guard textView.shouldChangeText(in: range, replacementString: piece.string) else { return nil }
        storage.replaceCharacters(in: range, with: piece)
        textView.didChangeText()
        return NSRange(location: range.location + (afterBreak ? 1 : 0), length: body.length)
    }

    /// Adds blocks under the one the caret is in, or on the caret's line if it's empty. The caret ends up after them.
    @discardableResult
    func insert(_ blocks: [MDBlock]) -> NSRange? {
        guard editing, kind == .markdown, !blocks.isEmpty, let textView, let storage = textView.textStorage else { return nil }
        var at = min(NSMaxRange(textView.selectedRange()), storage.length)
        let placed: NSRange?
        if onEmptyLine(at, in: storage) {
            placed = put(blocks, in: NSRange(location: at, length: 0))
        } else {
            while at < storage.length, !isBreak(at, in: storage) { at += 1 }
            placed = put(blocks, in: NSRange(location: at, length: 0), afterBreak: true)
        }
        if let placed { textView.setSelectedRange(NSRange(location: NSMaxRange(placed), length: 0)) }
        return placed
    }

    /// Opens an empty line under the block the caret ends: somewhere to type after a table or a divider.
    func lineAfter() {
        guard let textView, let storage = textView.textStorage else { return }
        let at = NSRange(location: min(textView.selectedRange().location, storage.length), length: 0)
        guard textView.shouldChangeText(in: at, replacementString: "\n") else { return }
        storage.replaceCharacters(in: at, with: PageRenderer.separator(theme: theme, zoom: zoom))
        textView.didChangeText()
        textView.setSelectedRange(NSRange(location: at.location + 1, length: 0))
    }

    /// A new widget already has a blank line below it. After a reload its neighbour may be right beside it.
    func typeBelowBlock(endingAt end: Int) {
        guard editing, let textView, let storage = textView.textStorage, end <= storage.length else { return }
        if isBreak(end, in: storage), onEmptyLine(end + 1, in: storage) {
            textView.setSelectedRange(NSRange(location: end + 1, length: 0))
        } else {
            textView.setSelectedRange(NSRange(location: end, length: 0))
            lineAfter()
        }
        textView.typingAttributes = PageRenderer.typing(level: 0, quote: false, theme: theme, zoom: zoom)
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    /// Return leaves at the end, Escape from anywhere. Empty code has one invisible character.
    func leaveCode(atEndOnly: Bool = false) -> Bool {
        guard editing, kind == .markdown, let textView, let storage = textView.textStorage else { return false }
        let caret = textView.selectedRange()
        guard caret.length == 0, let entry = shown.order.first(where: { $0.range.location <= caret.location && caret.location <= NSMaxRange($0.range) }),
              entry.range.location < storage.length,
              storage.attribute(HBKey.kind, at: entry.range.location, effectiveRange: nil) as? String == "code" else { return false }
        let end = NSMaxRange(entry.range)
        if atEndOnly, caret.location != end {
            let tail = NSRange(location: caret.location, length: end - caret.location)
            guard tail.length == 1, (storage.string as NSString).substring(with: tail) == PageRenderer.emptyCode else { return false }
        }
        typeBelowBlock(endingAt: end)
        return true
    }

    /// Open a line only when the slash is typed. A click alone must leave the document untouched.
    func prepareSlashLine(at: Int) -> Bool {
        guard let textView, let storage = textView.textStorage else { return false }
        func widget(_ index: Int) -> Bool {
            index >= 0 && index < storage.length && storage.attribute(HBKey.kind, at: index, effectiveRange: nil) as? String == "widget"
                && storage.attribute(HBKey.part, at: index, effectiveRange: nil) == nil
        }
        if widget(at - 1) {
            typeBelowBlock(endingAt: at)
        } else if widget(at), at == 0 || isBreak(at - 1, in: storage) {
            lineAfter()
            textView.setSelectedRange(NSRange(location: at, length: 0))
        }
        return caretOnEmptyLine
    }

    // MARK: Paragraph, heading, list, quote, code

    /// The style of the block the caret is in, for the edit bar. Nil in a table, a picture, or a mixed selection.
    var currentStyle: BlockStyle? {
        guard kind == .markdown, let textView, let storage = textView.textStorage else { return nil }
        let selection = textView.selectedRange()
        let blocks = touched(selection)
        guard blocks.count == 1, let entry = blocks.first else { return blocks.isEmpty ? .paragraph : nil }
        let at = min(max(selection.location, entry.range.location), max(NSMaxRange(entry.range) - 1, entry.range.location))
        guard at < storage.length else { return nil }
        let attrs = storage.attributes(at: at, effectiveRange: nil)
        if attrs[HBKey.part] != nil, (attrs[HBKey.kind] as? String) == "paragraph" { return .quote }
        switch attrs[HBKey.kind] as? String {
        case "paragraph": return .paragraph
        case "heading": return .heading(attrs[HBKey.level] as? Int ?? 1)
        case "code": return .code
        case "list":
            if (attrs[HBKey.checked] as? Int ?? -1) >= 0 { return .tasks }
            return (attrs[HBKey.ordered] as? Bool) == true ? .numbers : .bullets
        default: return nil
        }
    }

    private struct Unit {
        var inlines: [MDInline]
        var checked: Bool?
        var children: [MDBlock] = []
    }

    /// Makes the blocks the selection reaches paragraphs, headings, a list, a quote or code. Choosing what they
    /// already are turns them back into paragraphs. Tables, pictures and diagrams in between stay as they are.
    func setStyle(_ wanted: BlockStyle) {
        guard editing, kind == .markdown, let textView, let storage = textView.textStorage else { return }
        let selection = textView.selectedRange()
        let entries = touched(selection)
        let found = entries.compactMap { entry in block(entry.id).map { (range: entry.range, block: $0) } }
        guard let first = entries.first, let last = entries.last, found.count == entries.count else {
            if entries.isEmpty { startEmpty(wanted) }
            return
        }
        // Each list's items the selection reaches.
        let picked = found.map { entry -> ClosedRange<Int>? in
            guard case .list = entry.block else { return nil }
            return items(in: entry.range, touching: selection, storage: storage)
        }
        func isAlready(_ index: Int) -> Bool {
            switch (wanted, found[index].block) {
            case (.heading(let level), .heading(_, let own, _)): return level == own
            case (.code, .code(_, let language, _)): return language != "mermaid" && language != MDBlock.frontMatter
            case (.quote, .quote): return true
            case (.bullets, .list(_, false, _, let items)), (.tasks, .list(_, false, _, let items)):
                return picked[index].map { items[$0].allSatisfy { ($0.checked != nil) == (wanted == .tasks) } } ?? false
            case (.numbers, .list(_, true, _, _)): return true
            default: return false
            }
        }
        let style = found.indices.allSatisfy(isAlready) ? BlockStyle.paragraph : wanted
        var out: [MDBlock] = []
        var units: [Unit] = []
        var changed = false
        func flush() {
            guard !units.isEmpty else { return }
            out += blocks(from: units, as: style)
            units = []
            changed = true
        }
        if wanted == .quote {
            // A quote goes round whole blocks; choosing Quote inside one takes it off again.
            if found.count == 1, case .quote(_, let inner) = found[0].block { out = inner } else { out = [.quote(id: UUID(), blocks: found.map(\.block))] }
            changed = true
        } else {
            for (index, entry) in found.enumerated() {
                switch entry.block {
                case .paragraph(_, let inlines), .heading(_, _, let inlines):
                    units.append(Unit(inlines: inlines))
                case .code(_, let language, let text) where language != "mermaid" && language != MDBlock.frontMatter:
                    let lines = text.components(separatedBy: "\n").map { MDInline.text($0) }
                    units.append(Unit(inlines: Array(lines.map { [$0] }.joined(separator: [.hardBreak]))))
                case .list(let id, let ordered, let start, let items):
                    guard let range = picked[index] else { continue }
                    let listStyle = style == .bullets || style == .tasks || style == .numbers
                    if listStyle, ordered == (style == .numbers) {
                        // The same kind of list: its items change where they are, and it stays one list.
                        flush()
                        var items = items
                        for item in range { items[item].checked = style == .tasks ? (items[item].checked ?? false) : nil }
                        out.append(.list(id: id, ordered: ordered, start: start, items: items))
                        changed = true
                    } else {
                        if range.lowerBound > 0 {
                            flush()
                            out.append(.list(id: UUID(), ordered: ordered, start: start, items: Array(items[..<range.lowerBound])))
                        }
                        units += items[range].map { Unit(inlines: $0.inlines, checked: $0.checked, children: $0.children) }
                        if range.upperBound + 1 < items.count {
                            flush()
                            out.append(.list(id: UUID(), ordered: ordered, start: start &+ range.upperBound &+ 1, items: Array(items[(range.upperBound + 1)...])))
                        }
                    }
                default:
                    flush()
                    out.append(entry.block)
                }
            }
            flush()
        }
        guard changed else { return }
        let range = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
        let fromEnd = max(0, NSMaxRange(range) - NSMaxRange(selection))
        guard let placed = put(out, in: range) else { return }
        textView.setSelectedRange(NSRange(location: min(max(placed.location, NSMaxRange(placed) - fromEnd), storage.length), length: 0))
        if placed.length == 0 { startEmpty(style) }
    }

    private func blocks(from units: [Unit], as style: BlockStyle) -> [MDBlock] {
        switch style {
        case .paragraph, .quote:
            return units.flatMap { [.paragraph(id: UUID(), inlines: $0.inlines)] + $0.children }
        case .heading(let level):
            return units.flatMap { [.heading(id: UUID(), level: level, inlines: $0.inlines)] + $0.children }
        case .bullets, .numbers, .tasks:
            let items = units.map { MDListItem(checked: style == .tasks ? ($0.checked ?? false) : nil, inlines: $0.inlines, children: $0.children) }
            return [.list(id: UUID(), ordered: style == .numbers, start: 1, items: items)]
        case .code:
            return [.code(id: UUID(), language: nil, text: units.map { $0.inlines.plain }.joined(separator: "\n"))]
        }
    }

    /// The top-level items of the list in `range` that the selection reaches.
    private func items(in range: NSRange, touching selection: NSRange, storage: NSTextStorage) -> ClosedRange<Int> {
        let text = storage.string as NSString
        let selectionEnd = selection.length > 0 ? NSMaxRange(selection) - 1 : selection.location
        var item = -1
        var first: Int?
        var last = 0
        var at = range.location
        while at < NSMaxRange(range) {
            let line = text.lineRange(for: NSRange(location: at, length: 0))
            let marker = storage.attribute(HBKey.marker, at: at, effectiveRange: nil) as? Int ?? 0
            let depth = storage.attribute(HBKey.depth, at: at, effectiveRange: nil) as? Int ?? 0
            if item < 0 || (marker > 0 && depth == 0) { item += 1 }
            let end = min(NSMaxRange(line), NSMaxRange(range))
            if selection.location <= end, selectionEnd >= at {
                if first == nil { first = item }
                last = item
            }
            at = NSMaxRange(line)
        }
        return (first ?? 0)...max(last, first ?? 0)
    }

    /// On an empty line there's no text to restyle: what's typed next takes the style, and a list or code block
    /// starts with its first empty line.
    private func startEmpty(_ style: BlockStyle) {
        guard let textView else { return }
        func typing(level: Int, quote: Bool) {
            var attrs = PageRenderer.typing(level: level, quote: quote, theme: theme, zoom: zoom)
            attrs[HBKey.chosen] = true
            textView.typingAttributes = attrs
        }
        switch style {
        case .paragraph: typing(level: 0, quote: false)
        case .heading(let level): typing(level: level, quote: false)
        case .quote: typing(level: 0, quote: true)
        case .bullets, .numbers, .tasks:
            insert([.list(id: UUID(), ordered: style == .numbers, start: 1, items: [MDListItem(checked: style == .tasks ? false : nil, inlines: [])])])
        case .code:
            insert([.code(id: UUID(), language: nil, text: "")])
        }
    }

    // MARK: Markdown typed on the page

    /// The second closing star finishes **words**. A backslash before the opening pair keeps both pairs literal.
    func completeBold(before at: Int) -> Bool {
        guard editing, kind == .markdown, let textView, let storage = textView.textStorage,
              at >= 4, at <= storage.length else { return false }
        let text = storage.string as NSString
        guard text.substring(with: NSRange(location: at - 1, length: 1)) == "*" else { return false }
        let start = text.lineRange(for: NSRange(location: at - 1, length: 0)).location
        let line = text.substring(with: NSRange(location: start, length: at - start - 1))
        guard let opening = line.range(of: "**", options: .backwards) else { return false }
        let before = line[..<opening.lowerBound], words = line[opening.upperBound...]
        guard before.last != "*", let first = words.first, let last = words.last,
              !first.isWhitespace, !last.isWhitespace, first != "*", last != "*", last != "\\",
              !words.contains("`"), !before.contains("`") || !MarkdownParser.outsideCode(before).contains("`") else { return false }

        let escaped = before.last == "\\"
        let from = start + before.utf16.count - (escaped ? 1 : 0)
        let range = NSRange(location: from, length: at - from)
        var plain = true
        storage.enumerateAttributes(in: range) { attrs, _, stop in
            if attrs[HBKey.kind] as? String == "code" ||
                [HBKey.code, HBKey.fromTag, HBKey.tag, HBKey.image, HBKey.math, HBKey.definition,
                 HBKey.verbatim, HBKey.footnote, .link, .attachment].contains(where: { attrs[$0] != nil }) {
                plain = false
                stop.pointee = true
            }
        }
        guard plain else { return false }
        let base = textView.typingAttributes
        let piece: NSMutableAttributedString
        if escaped {
            piece = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: NSRange(location: from + 1, length: range.length - 1)))
            piece.append(NSAttributedString(string: "*", attributes: base))
        } else {
            let inner = NSRange(location: from + 2, length: words.utf16.count)
            piece = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: inner))
            let all = NSRange(location: 0, length: piece.length)
            piece.enumerateAttributes(in: all) { attrs, span, _ in
                guard let font = attrs[.font] as? NSFont else { return }
                let bold = Typography.font(font.pointSize, level: attrs[HBKey.level] as? Int ?? 0, bold: true,
                                           italic: NSFontManager.shared.traits(of: font).contains(.italicFontMask),
                                           list: attrs[HBKey.kind] as? String == "list", theme: theme)
                piece.addAttribute(.font, value: bold, range: span)
            }
            piece.addAttribute(HBKey.strong, value: true, range: all)
        }
        replaceInline(range, with: piece)
        textView.typingAttributes = base
        return true
    }

    /// Called as a space is typed at `at`. A Markdown marker at the start of a paragraph (`#`, `-`, `1.`, `>`, `[]`)
    /// becomes the block it stands for, and `[]` at the start of a list item makes it a task. Undo puts the
    /// marker back as text.
    func typedMarker(before at: Int) -> Bool {
        guard editing, kind == .markdown, let textView, let storage = textView.textStorage, at <= storage.length else { return false }
        let text = storage.string as NSString
        func marker(_ index: Int) -> Int { storage.attribute(HBKey.marker, at: index, effectiveRange: nil) as? Int ?? 0 }
        var start = at
        while start > 0, at - start < 7, !isBreak(start - 1, in: storage), text.character(at: start - 1) != 10, marker(start - 1) == 0 { start -= 1 }
        guard start < at, let style = BlockStyle(marker: text.substring(with: NSRange(location: start, length: at - start))) else { return false }
        let attrs = storage.attributes(at: start, effectiveRange: nil)
        let lineStart = start == 0 || isBreak(start - 1, in: storage)
        let itemStart = start > 0 && marker(start - 1) > 0
        guard attrs[HBKey.part] == nil, attrs[.attachment] == nil, attrs[HBKey.code] == nil else { return false }
        guard (lineStart && (attrs[HBKey.kind] as? String) == "paragraph") || (itemStart && style == .tasks) else { return false }
        let prefix = NSRange(location: start, length: at - start)
        let undo = textView.undoManager
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping() }
        guard textView.shouldChangeText(in: prefix, replacementString: "") else { return false }
        storage.replaceCharacters(in: prefix, with: "")
        textView.didChangeText()
        textView.setSelectedRange(NSRange(location: start, length: 0))
        setStyle(style)
        return true
    }

    /// Called as Return is pressed. A paragraph that is just ``` (and a language, if any) becomes a code block,
    /// and one that is just `---` a divider.
    func typedBlock(at selection: NSRange) -> Bool {
        let entries = touched(selection)
        guard editing, selection.length == 0, entries.count == 1, let entry = entries.first, NSMaxRange(entry.range) == selection.location,
              let textView, case .paragraph(_, let inlines)? = block(entry.id) else { return false }
        let text = inlines.plain
        let new: MDBlock
        if text.hasPrefix("```"), !text.dropFirst(3).contains(where: { $0 == "`" || $0.isWhitespace }) {
            new = .code(id: UUID(), language: text.count > 3 ? String(text.dropFirst(3)) : nil, text: "")
        } else if ["---", "***", "___"].contains(text) {
            new = .rule(id: UUID())
        } else {
            return false
        }
        guard let placed = put([new], in: entry.range) else { return false }
        textView.setSelectedRange(NSRange(location: NSMaxRange(placed), length: 0))
        if case .code(_, let language, _) = new, language != "mermaid" { return true }
        lineAfter()
        return true
    }

    /// Backspace at the start of a list item moves it out a level, and at the outer level makes it a paragraph.
    /// At the start of a heading it makes a paragraph too. Anywhere else it's left to the text view.
    func backspaceAtBlockStart() -> Bool {
        guard editing, kind == .markdown, let textView, let storage = textView.textStorage else { return false }
        let selection = textView.selectedRange()
        let at = selection.location
        guard selection.length == 0, at <= storage.length else { return false }
        func attribute(_ key: NSAttributedString.Key, _ index: Int) -> Any? {
            index >= 0 && index < storage.length ? storage.attribute(key, at: index, effectiveRange: nil) : nil
        }
        if (attribute(HBKey.marker, at - 1) as? Int ?? 0) > 0, (attribute(HBKey.marker, at) as? Int ?? 0) == 0, attribute(HBKey.part, at - 1) == nil {
            if (attribute(HBKey.depth, at - 1) as? Int ?? 0) > 0 { return shiftListItem(by: -1) }
            setStyle(.paragraph)
            return true
        }
        if at < storage.length, at == 0 || isBreak(at - 1, in: storage), (attribute(HBKey.kind, at) as? String) == "heading", attribute(HBKey.part, at) == nil {
            setHeading(0)
            return true
        }
        return false
    }

    /// Tab and Shift-Tab in a list: the caret's item, and the items under it, move in or out a level. True
    /// whenever the caret is in a list, so Tab never types a tab into one.
    func shiftListItem(by delta: Int) -> Bool {
        guard editing, kind == .markdown, let textView, let storage = textView.textStorage else { return false }
        let selection = textView.selectedRange()
        let entries = touched(selection)
        guard entries.count == 1, let entry = entries.first, case .list(let id, let ordered, let start, let items)? = block(entry.id) else { return false }
        /// Where each item's text starts, top to bottom.
        func starts(in range: NSRange) -> [Int] {
            let text = storage.string as NSString
            var result: [Int] = []
            var at = range.location
            while at < NSMaxRange(range) {
                let line = text.lineRange(for: NSRange(location: at, length: 0))
                var prefix = NSRange(location: at, length: 0)
                if (storage.attribute(HBKey.marker, at: at, longestEffectiveRange: &prefix, in: line) as? Int ?? 0) > 0 { result.append(NSMaxRange(prefix)) }
                at = NSMaxRange(line)
            }
            return result
        }
        let before = starts(in: entry.range)
        guard let line = before.lastIndex(where: { $0 <= selection.location }),
              let moved = ListOutline.shifted(ListOutline.lines(of: items, ordered: ordered), at: line, by: delta),
              let placed = put([ListOutline.list(id: id, start: start, lines: moved)], in: entry.range) else { return true }
        let after = starts(in: placed)
        let caret = after.indices.contains(line) ? after[line] + selection.location - before[line] : NSMaxRange(placed)
        textView.setSelectedRange(NSRange(location: min(caret, NSMaxRange(placed)), length: 0))
        return true
    }

    // MARK: Insert

    func insert(_ item: Insertable) {
        guard editing, kind == .markdown else { return }
        switch item {
        case .image:
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.image]
            panel.allowsMultipleSelection = true
            panel.prompt = "Insert"
            if panel.runModal() == .OK { insertImages(panel.urls) }
        case .contents:
            if let list = HeadingOutline.contents(in: document) { insert([list]) }
        case .table:
            let id = UUID()
            let header = (1...3).map { MDCell(inlines: [.text("Column \($0)")]) }
            let rows = Array(repeating: Array(repeating: MDCell(inlines: []), count: 3), count: 2)
            guard insert([.table(id: id, align: [.left, .left, .left], header: header, rows: rows)]) != nil else { return }
            lineAfter()
            // The table's view joins the page when it's first drawn.
            textView?.displayIfNeeded()
            widgets.liveViews.compactMap { $0 as? TableBlockView }.first { $0.blockID == id }?.focusFirstCell()
        case .code:
            insert([.code(id: UUID(), language: nil, text: "")])
        case .diagram:
            if insert([.code(id: UUID(), language: "mermaid", text: "flowchart LR\n  A[Start] --> B[Finish]")]) != nil { lineAfter() }
        case .math:
            if insert([.math(id: UUID(), latex: "a^2 + b^2 = c^2")]) != nil { lineAfter() }
        case .divider:
            if insert([.rule(id: UUID())]) != nil { lineAfter() }
        case .note, .tip, .important, .warning, .caution:
            guard let kind = CalloutKind(rawValue: item.rawValue) else { return }
            let body = MDBlock.paragraph(id: UUID(), inlines: [.text("Write here.")])
            let id = UUID()
            guard insert([.callout(id: id, kind: kind, title: kind.title, blocks: [body])]) != nil else { return }
            lineAfter()
            textView?.displayIfNeeded()
            widgets.liveViews.compactMap { $0 as? CalloutBlockView }.first { $0.blockID == id }?.focusBody()
        case .html, .centered, .folding:
            // Ready-made, and open in its editor with the part to type over selected.
            guard let template = item.template else { return }
            let id = UUID()
            guard insert([.html(id: id, source: template.source)]) != nil else { return }
            lineAfter()
            textView?.displayIfNeeded()
            widgets.liveViews.compactMap { $0 as? HTMLBlockView }.first { $0.blockID == id }?.openEditor(selecting: template.placeholder)
        }
    }

    /// Pictures as blocks of their own, under the caret's block.
    func insertImages(_ files: [URL]) {
        let blocks = files.map { MDBlock.image(id: UUID(), alt: $0.deletingPathExtension().lastPathComponent, url: linkPath(to: $0, copying: true)) }
        if insert(blocks) != nil { lineAfter() }
    }

    /// A picture from the clipboard (a screenshot, say), saved as a PNG beside the document and inserted.
    /// False when the document has no folder yet.
    func insertImage(png: Data) -> Bool {
        guard let folder = baseURL else {
            let alert = NSAlert()
            alert.messageText = "Save this page first"
            alert.informativeText = "A pasted picture is saved in an “images” folder beside the page, and a new page has no folder until it’s saved."
            alert.runModal()
            return false
        }
        let images = folder.appendingPathComponent("images", isDirectory: true)
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate, .withTime]).replacingOccurrences(of: "T", with: " ")
        var file = images.appendingPathComponent("Pasted \(stamp).png")
        var copy = 2
        while FileManager.default.fileExists(atPath: file.path) {
            file = images.appendingPathComponent("Pasted \(stamp) \(copy).png")
            copy += 1
        }
        do {
            try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
            try png.write(to: file)
        } catch {
            NSApp.presentError(error)
            return false
        }
        insertImages([file])
        return true
    }

    /// How a link from this document to `file` is written: relative to the document's folder, with the characters
    /// a Markdown link can't hold percent-encoded. A picture from outside the document's folder, its repository
    /// and the window's sidebar folders is copied into "images" beside the document first, so the two stay
    /// together. A document that isn't saved yet has no folder, and gets the file's full path.
    func linkPath(to file: URL, copying: Bool = false) -> String {
        var file = file.standardizedFileURL
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "()")
        func encoded(_ path: String) -> String { path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path }
        guard let folder = baseURL?.standardizedFileURL else { return encoded(file.path) }
        let roots = ([folder] + linkRoots()).map { $0.standardizedFileURL.path }
        if copying, !roots.contains(where: { file.path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }), let copy = Self.copy(file, intoImagesOf: folder) {
            file = copy
        }
        let from = folder.pathComponents
        let to = file.pathComponents
        var shared = 0
        while shared < min(from.count, to.count - 1), from[shared] == to[shared] { shared += 1 }
        return encoded((Array(repeating: "..", count: from.count - shared) + to[shared...]).joined(separator: "/"))
    }

    /// The copy of a picture in the document's "images" folder: the one already there if it's the same file,
    /// otherwise a new one, numbered if the name is taken. Nil if it can't be copied.
    private static func copy(_ file: URL, intoImagesOf folder: URL) -> URL? {
        let files = FileManager.default
        let images = folder.appendingPathComponent("images", isDirectory: true)
        let stem = file.deletingPathExtension().lastPathComponent
        var target = images.appendingPathComponent(file.lastPathComponent)
        var copy = 2
        while files.fileExists(atPath: target.path) {
            if files.contentsEqual(atPath: target.path, andPath: file.path) { return target }
            target = images.appendingPathComponent("\(stem) \(copy)").appendingPathExtension(file.pathExtension)
            copy += 1
        }
        do {
            try files.createDirectory(at: images, withIntermediateDirectories: true)
            try files.copyItem(at: file, to: target)
            return target
        } catch {
            return nil
        }
    }

    /// A link typed in at `index` (the caret if nil): its words, styled as the text around them.
    func insertLink(text: String, target: String, at index: Int? = nil) {
        guard editing, kind == .markdown, !text.isEmpty, let textView, let storage = textView.textStorage else { return }
        if let index { textView.setSelectedRange(NSRange(location: min(index, storage.length), length: 0)) }
        let selection = textView.selectedRange()
        var attrs = typingAttributes(proposed: textView.typingAttributes)
        attrs[.link] = target
        if let wiki = WikiLink(target) { attrs[HBKey.reference] = ReferenceMark(wiki: wiki) }
        attrs[.foregroundColor] = theme.link
        attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        guard textView.shouldChangeText(in: selection, replacementString: text) else { return }
        storage.replaceCharacters(in: selection, with: NSAttributedString(string: text, attributes: attrs))
        textView.didChangeText()
        textView.setSelectedRange(NSRange(location: selection.location + (text as NSString).length, length: 0))
    }

    /// Files and web addresses dropped on the page at `index`: pictures become picture blocks, other files
    /// links to them, and web addresses links.
    func drop(_ urls: [URL], titles: [String?], at index: Int) -> Bool {
        guard editing, kind == .markdown, !urls.isEmpty, let textView, let storage = textView.textStorage else { return false }
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: min(index, storage.length), length: 0))
        let pictures = urls.filter { $0.isFileURL && UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
        for (offset, url) in urls.enumerated() where !pictures.contains(url) {
            let title = titles.indices.contains(offset) ? titles[offset] : nil
            let target = url.isFileURL ? linkPath(to: url) : url.absoluteString
            let words = title.flatMap { $0.isEmpty ? nil : $0 } ?? (url.isFileURL ? url.deletingPathExtension().lastPathComponent : url.absoluteString)
            if offset > 0 { textView.insertText(" ", replacementRange: textView.selectedRange()) }
            insertLink(text: words, target: target)
        }
        if !pictures.isEmpty { insertImages(pictures) }
        return true
    }

    /// Markdown from the clipboard. One paragraph goes in at the caret as plain text, or with its links by reference
    /// as those links. Anything with structure (headings, lists, several paragraphs) becomes blocks under the caret's
    /// block. A web address pasted over a selection links it. False when there's nothing here to handle, and the
    /// text view pastes as usual.
    func paste(_ text: String) -> Bool {
        guard editing, kind == .markdown, let textView else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if textView.selectedRange().length > 0, LinkCheck.isWeb(trimmed), !trimmed.contains(where: \.isWhitespace) {
            link(selectionTo: trimmed)
            return true
        }
        let blocks = MDDocument.parse(text, definitions: document.definitions).blocks
        if blocks.count == 1, case .paragraph(_, let inlines) = blocks[0], !trimmed.contains("\n") { return paste(line: inlines) }
        guard !blocks.isEmpty, textView.selectedRange().length == 0 else { return false }
        return insert(blocks) != nil
    }

    /// Only the closing keystroke converts the brackets. Undo puts the typed source back.
    func completeWikiLink(before at: Int) -> Bool {
        guard editing, kind == .markdown, let storage = textView?.textStorage, at >= 4, at <= storage.length else { return false }
        if case .code = currentStyle { return false }
        let text = storage.string as NSString
        guard text.substring(with: NSRange(location: at - 1, length: 1)) == "]" else { return false }
        let start = text.lineRange(for: NSRange(location: at - 1, length: 0)).location
        let opening = text.range(of: "[[", options: .backwards, range: NSRange(location: start, length: at - start))
        guard opening.location != NSNotFound else { return false }
        if opening.location > start, ["!", "\\"].contains(text.substring(with: NSRange(location: opening.location - 1, length: 1))) { return false }
        let range = NSRange(location: opening.location, length: at - opening.location)
        guard let wiki = WikiLink(text.substring(with: range) + "]") else { return false }
        var plain = true
        storage.enumerateAttributes(in: range) { attrs, _, stop in
            if [HBKey.code, .link, HBKey.tag, HBKey.image, HBKey.math, HBKey.definition, .attachment].contains(where: { attrs[$0] != nil }) {
                plain = false
                stop.pointee = true
            }
        }
        return plain && paste(line: [.wiki(wiki)], replacing: range)
    }

    /// A pasted line with links by reference (or Markdown kept as written) in it, at the caret, so it's saved as it
    /// was written. False for a line of words, or with other Markdown in it, which the text view pastes as usual; so
    /// does a caret in code, a link, a tag or Markdown kept as written, whose text is what's pasted there.
    private func paste(line inlines: [MDInline], replacing range: NSRange? = nil) -> Bool {
        guard let textView, inlines.contains(where: { if case .text = $0 { return false }; return true }) else { return false }
        if case .code = currentStyle { return false }
        let base = typingAttributes(proposed: textView.typingAttributes)
        guard [HBKey.code, .link, HBKey.tag, HBKey.verbatim, HBKey.definition, HBKey.math].allSatisfy({ base[$0] == nil }) else { return false }
        let line = NSMutableAttributedString()
        for inline in inlines {
            var attrs = base
            let words: String
            switch inline {
            case .text(let value):
                words = value
            case .verbatim(let raw):
                words = raw
                attrs[HBKey.verbatim] = true
            case .wiki(let wiki):
                words = wiki.words
                attrs[.link] = wiki.source
                attrs[.foregroundColor] = theme.link
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attrs[HBKey.reference] = ReferenceMark(wiki: wiki)
            case .reference(let text, let label, let url, let written):
                guard text.count == 1, case .text(let value) = text[0] else { return false }
                words = value
                attrs[.link] = url
                attrs[.foregroundColor] = theme.link
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                attrs[HBKey.reference] = ReferenceMark(label: label, words: MarkdownSerializer.serializeInlines(text), written: written, url: url)
            default:
                return false
            }
            line.append(NSAttributedString(string: words, attributes: attrs))
        }
        replaceInline(range ?? textView.selectedRange(), with: line)
        return true
    }

    private func replaceInline(_ range: NSRange, with line: NSAttributedString) {
        guard let textView, let storage = textView.textStorage,
              textView.shouldChangeText(in: range, replacementString: line.string) else { return }
        storage.replaceCharacters(in: range, with: line)
        textView.didChangeText()
        textView.setSelectedRange(NSRange(location: range.location + line.length, length: 0))
    }

    /// Makes the selection a link to `target`, or with an empty target, plain text again.
    func link(selectionTo target: String) {
        let range = selection
        restyle(range) { storage in
            if target.isEmpty {
                storage.removeAttribute(.link, range: range)
                storage.removeAttribute(.underlineStyle, range: range)
                storage.addAttribute(.foregroundColor, value: theme.ink, range: range)
            } else {
                storage.addAttribute(.link, value: target, range: range)
                if let wiki = WikiLink(target) { storage.addAttribute(HBKey.reference, value: ReferenceMark(wiki: wiki), range: range) }
                storage.addAttribute(.foregroundColor, value: theme.link, range: range)
                storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            }
        }
    }
}

/// A menu item that runs a closure.
final class ActionMenuItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, symbol: String? = nil, _ run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func fire() { run() }
}
