import AppKit

/// Something `/` can make: a block style or an inserted block, found by typing part of its name.
@MainActor
struct SlashCommand {
    let title: String
    let symbol: String
    /// What people type for it besides its title: `h1`, `todo`, `hr`.
    let keywords: [String]
    /// Drawn in the symbol's place, in a size of its own: the headings' H1 to H4, largest first.
    var badge: (text: String, size: CGFloat)? = nil
    let run: @MainActor (PageController) -> Void

    static let all: [SlashCommand] = {
        func style(_ style: BlockStyle, _ symbol: String, _ keywords: [String]) -> SlashCommand {
            SlashCommand(title: style.title, symbol: symbol, keywords: keywords) { $0.setStyle(style) }
        }
        func heading(_ level: Int, _ keywords: [String]) -> SlashCommand {
            SlashCommand(title: BlockStyle.heading(level).title, symbol: "", keywords: keywords, badge: ("H\(level)", 15.5 - CGFloat(level) * 1.5)) { $0.setStyle(.heading(level)) }
        }
        func insert(_ item: Insertable, _ keywords: [String]) -> SlashCommand {
            SlashCommand(title: item.title.replacingOccurrences(of: "…", with: ""), symbol: item.symbol, keywords: keywords) { $0.insert(item) }
        }
        return [
            heading(1, ["h1", "title", "#"]),
            heading(2, ["h2", "##"]),
            heading(3, ["h3", "###"]),
            heading(4, ["h4", "####"]),
            style(.bullets, "list.bullet", ["bullets", "list", "ul"]),
            style(.numbers, "list.number", ["numbers", "ol", "1"]),
            style(.tasks, "checklist", ["todo", "checkbox", "check"]),
            style(.quote, "text.quote", ["blockquote"]),
            insert(.image, ["picture", "photo", "img"]),
            insert(.table, ["grid"]),
            insert(.code, ["pre", "snippet"]),
            insert(.diagram, ["mermaid", "chart", "flow"]),
            insert(.math, ["math", "latex", "equation"]),
            insert(.divider, ["hr", "rule", "line", "separator"]),
            insert(.note, ["callout", "info"]),
            insert(.tip, ["hint"]),
            insert(.important, []),
            insert(.warning, []),
            insert(.caution, ["danger"]),
            // `/html` lists all five.
            insert(.html, ["html", "raw"]),
            insert(.centered, ["html", "center", "align", "middle"]),
            insert(.sizedPicture, ["html", "width", "size", "resize"]),
            insert(.folding, ["html", "details", "summary", "collapse", "fold", "toggle"]),
            insert(.pictureGrid, ["html", "gallery", "side by side"])
        ]
    }()

    /// The commands a query finds, best first: those it starts a keyword or a word of the title of, then those
    /// that merely contain it. Spaces don't count, so `heading2` and `h2` both find Heading 2.
    static func matching(_ query: String) -> [SlashCommand] {
        let query = query.lowercased().filter { !$0.isWhitespace }
        guard !query.isEmpty else { return all }
        func rank(_ command: SlashCommand) -> Int? {
            let title = command.title.lowercased()
            let squeezed = title.filter { !$0.isWhitespace }
            if command.keywords.contains(query) { return 0 }
            if squeezed.hasPrefix(query) || command.keywords.contains(where: { $0.hasPrefix(query) }) { return 1 }
            if title.split(separator: " ").contains(where: { $0.hasPrefix(query) }) { return 2 }
            return squeezed.contains(query) ? 3 : nil
        }
        return all.enumerated().compactMap { index, command in rank(command).map { ($0, index, command) } }
            .sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }
}

/// The list under a `/` being typed. The page keeps the keyboard; this only shows the matches and takes clicks.
final class SlashList: NSView {
    var commands: [SlashCommand] = [] { didSet { needsDisplay = true } }
    var selected = 0 { didSet { needsDisplay = true } }
    var theme: HBTheme = .paper
    var onPick: ((Int) -> Void)?
    static let rowHeight: CGFloat = 28
    static let width: CGFloat = 240
    var width = SlashList.width
    static let maxRows = 9
    override var isFlipped: Bool { true }

    /// Rows in view: all of them up to nine; past that nine and a half, so the half row says there are more.
    private var rowsInView: CGFloat {
        commands.count > Self.maxRows ? CGFloat(Self.maxRows) + 0.5 : CGFloat(commands.count)
    }

    /// How many rows are scrolled off the top (half a row at the end), so the highlighted one is always wholly in view.
    private var offset: CGFloat {
        max(0, min(CGFloat(selected - Self.maxRows + 1), CGFloat(commands.count) - rowsInView))
    }

    var listSize: NSSize {
        NSSize(width: width, height: rowsInView * Self.rowHeight + 8)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel("Blocks matching what you typed after the slash")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityValue() -> Any? {
        commands.indices.contains(selected) ? commands[selected].title : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = SafePath.rounded(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 8)
        theme.codeBackground.setFill()
        box.fill()
        theme.rule.setStroke()
        box.stroke()
        let inside = bounds.insetBy(dx: 0, dy: 4)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: inside).addClip()
        let firstRow = Int(offset.rounded(.down))
        for index in firstRow..<min(commands.count, firstRow + Self.maxRows + 2) {
            let frame = NSRect(x: 4, y: 4 + (CGFloat(index) - offset) * Self.rowHeight, width: bounds.width - 8, height: Self.rowHeight)
            let on = index == selected
            if on {
                theme.accent.setFill()
                SafePath.rounded(frame, radius: 6).fill()
            }
            // On the accent, the page's colour: the accent is lifted to 4.5:1 against the page, so it reads both ways.
            let ink = on ? theme.paper : theme.ink
            if let badge = commands[index].badge {
                let text = NSAttributedString(string: badge.text, attributes: [.font: NSFont.systemFont(ofSize: badge.size, weight: .bold), .foregroundColor: ink])
                let size = text.size()
                text.draw(at: NSPoint(x: frame.minX + 8 + (18 - size.width) / 2, y: frame.midY - size.height / 2))
            } else {
                // Heavier on the accent, where a thin glyph faded into the fill.
                let config = NSImage.SymbolConfiguration(pointSize: 13, weight: on ? .semibold : .regular).applying(NSImage.SymbolConfiguration(paletteColors: [ink]))
                if let icon = NSImage(systemSymbolName: commands[index].symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                    icon.draw(in: NSRect(x: frame.minX + 8 + (18 - icon.size.width) / 2, y: frame.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height))
                }
            }
            let title = NSAttributedString(string: commands[index].title, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: ink])
            title.draw(at: NSPoint(x: frame.minX + 34, y: frame.midY - title.size().height / 2))
        }
        // A fade where rows go on past the edge.
        let fade: CGFloat = 14
        // Solid at the edge, clear `fade` points in.
        func fadeOut(from edge: CGFloat, to clear: CGFloat) {
            NSBezierPath(rect: NSRect(x: 1, y: min(edge, clear), width: bounds.width - 2, height: abs(clear - edge))).addClip()
            NSGradient(starting: theme.codeBackground, ending: theme.codeBackground.withAlphaComponent(0))?
                .draw(from: NSPoint(x: 0, y: edge), to: NSPoint(x: 0, y: clear), options: [])
        }
        if offset > 0 {
            NSGraphicsContext.saveGraphicsState()
            fadeOut(from: inside.minY, to: inside.minY + fade)
            NSGraphicsContext.restoreGraphicsState()
        }
        if offset + rowsInView < CGFloat(commands.count) {
            NSGraphicsContext.saveGraphicsState()
            fadeOut(from: inside.maxY, to: inside.maxY - fade)
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    override func mouseDown(with event: NSEvent) {
        let row = Int(((convert(event.locationInWindow, from: nil).y - 4) / Self.rowHeight + offset).rounded(.down))
        if commands.indices.contains(row) { onPick?(row) }
    }
}

extension PageController {
    /// A `/` was typed on an empty line, at `start`. What's typed after it narrows the list: `/h2`, `/table`.
    func beginSlash(at start: Int, trigger: Character = "/") {
        slashStart = start
        slashTrigger = trigger
        updateSlash()
    }

    /// Whether `location` starts a word: the line's start, or after a space or an opening bracket.
    func atWordStart(_ location: Int) -> Bool {
        guard let storage = textView?.textStorage, location > 0 else { return true }
        guard let before = (storage.string as NSString).substring(with: NSRange(location: location - 1, length: 1)).unicodeScalars.first else { return true }
        return CharacterSet.whitespacesAndNewlines.contains(before) || "([{\"'“‘".unicodeScalars.contains(before)
    }

    /// `@`'s rows: this file's headings, then the Markdown files a link can point at (the Link dialog's), each
    /// writing a plain relative link as that dialog does.
    func atRows(_ query: String) -> [SlashCommand] {
        let query = query.lowercased()
        func hit(_ text: String) -> Bool { query.isEmpty || text.lowercased().contains(query) }
        var rows = headings.filter { hit($0.title) }.map { heading in
            SlashCommand(title: heading.title, symbol: "number", keywords: []) { $0.insertLink(text: heading.title, target: "#" + LinkCheck.slug(heading.title)) }
        }
        for file in linkTargets() where file != fileURL?.standardizedFileURL && rows.count < 60 {
            let path = linkPath(to: file)
            let shown = path.removingPercentEncoding ?? path
            guard hit(shown) else { continue }
            rows.append(SlashCommand(title: shown, symbol: "doc.text", keywords: []) { $0.insertLink(text: file.deletingPathExtension().lastPathComponent, target: path) })
        }
        return rows
    }

    /// What's typed after the slash so far, or nil once the caret has left it or a space has ended it.
    private var slashQuery: String? {
        guard let start = slashStart, let textView, let storage = textView.textStorage else { return nil }
        let selection = textView.selectedRange()
        guard editing, selection.length == 0, selection.location > start, selection.location <= storage.length else { return nil }
        let typed = (storage.string as NSString).substring(with: NSRange(location: start, length: selection.location - start))
        guard typed.first == slashTrigger, !typed.contains(where: { $0.isWhitespace || $0.isNewline || $0 == "\u{FFFC}" }), typed.count <= 40 else { return nil }
        return String(typed.dropFirst())
    }

    /// Called after every edit and caret move while a slash is open: shows the matches, or closes the list.
    func updateSlash() {
        guard slashStart != nil else { return }
        guard let query = slashQuery, let textView, let layout = textView.layoutManager, let container = textView.textContainer, let start = slashStart else {
            endSlash()
            return
        }
        let matches = slashTrigger == "@" ? atRows(query) : SlashCommand.matching(query)
        guard !matches.isEmpty else {
            // Nothing by that name: the text is just text, but a Backspace may bring matches back.
            slashList?.isHidden = true
            slashList?.commands = []
            return
        }
        let list = slashList ?? SlashList(frame: .zero)
        if slashList == nil {
            list.onPick = { [weak self] index in self?.pickSlash(index) }
            textView.addSubview(list)
            slashList = list
        }
        list.theme = theme
        list.width = slashTrigger == "@" ? 340 : SlashList.width
        list.setAccessibilityLabel(slashTrigger == "@" ? "Headings and files matching what you typed after the @" : "Blocks matching what you typed after the slash")
        list.commands = matches
        list.selected = min(list.selected, matches.count - 1)
        list.isHidden = false
        // Under the slash, or above it when the window ends first.
        let line = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: NSRange(location: start, length: 1), actualCharacterRange: nil), in: container)
            .offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
        let size = list.listSize
        let below = line.maxY + 4
        let fits = below + size.height <= textView.visibleRect.maxY
        list.frame = NSRect(x: min(line.minX, max(8, textView.bounds.width - size.width - 8)), y: fits ? below : line.minY - 4 - size.height, width: size.width, height: size.height)
    }

    func endSlash() {
        slashStart = nil
        slashList?.removeFromSuperview()
        slashList = nil
    }

    /// The keys the list takes while it's showing: arrows move, Return or Tab picks, Escape closes it and leaves
    /// what was typed.
    func slashKey(_ command: Selector) -> Bool {
        guard slashStart != nil, let list = slashList, !list.isHidden, !list.commands.isEmpty else { return false }
        switch command {
        case #selector(NSResponder.moveDown(_:)): list.selected = (list.selected + 1) % list.commands.count
        case #selector(NSResponder.moveUp(_:)): list.selected = (list.selected + list.commands.count - 1) % list.commands.count
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)): pickSlash(list.selected)
        case #selector(NSResponder.cancelOperation(_:)): endSlash()
        default: return false
        }
        return true
    }

    /// Takes the slash and what was typed after it off the page, then makes the block. One undo step.
    private func pickSlash(_ index: Int) {
        guard let start = slashStart, let list = slashList, list.commands.indices.contains(index),
              let textView, let storage = textView.textStorage else { return }
        let command = list.commands[index]
        let typed = NSRange(location: start, length: max(0, min(textView.selectedRange().location, storage.length) - start))
        endSlash()
        let undo = textView.undoManager
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping() }
        guard textView.shouldChangeText(in: typed, replacementString: "") else { return }
        storage.replaceCharacters(in: typed, with: "")
        textView.didChangeText()
        textView.setSelectedRange(NSRange(location: start, length: 0))
        textView.window?.makeFirstResponder(textView)
        command.run(self)
    }
}
