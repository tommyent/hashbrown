import AppKit

/// Something `/` can make: a block style or an inserted block, found by typing part of its name.
@MainActor
struct SlashCommand {
    let title: String
    let symbol: String
    /// What people type for it besides its title: `h1`, `todo`, `hr`.
    let keywords: [String]
    /// Drawn in the symbol's place, largest first.
    var badge: (text: String, size: CGFloat)? = nil
    /// Said after the title, quieter: the folder an `@` row's file is in.
    var detail: String? = nil
    /// Optional work run before the trigger text is removed (e.g. creating a file for `@`).
    /// Returning a reason leaves the page untouched and shows that reason in the list.
    var prepare: (@MainActor (PageController) -> String?)? = nil
    /// Whether this row must be chosen explicitly (arrow keys or click) instead of being auto-selected for Return/Tab.
    var explicitPick = false
    /// Ask before consuming the trigger, so Cancel leaves the typed text intact.
    var prompt: (@MainActor (PageController) -> Action?)? = nil
    typealias Action = @MainActor (PageController) -> Void
    let run: @MainActor (PageController) -> Void

    static let file = SlashCommand(title: "Link to File…", symbol: "doc", keywords: ["file", "attach"], detail: "@", prompt: { page in
        let panel = NSOpenPanel()
        panel.directoryURL = page.baseURL
        panel.prompt = "Link"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return { $0.insertLink(text: url.deletingPathExtension().lastPathComponent, target: $0.linkPath(to: url)) }
    }) { _ in }

    static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private struct InvalidAddress: LocalizedError {
        var errorDescription: String? { "Enter a full web address starting with https:// or http://, such as https://example.com." }
    }

    static func webBlock(_ input: String, embed: Bool) throws -> MDBlock {
        let address = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard LinkCheck.isWeb(address), !address.contains(where: { $0.isWhitespace || $0 == "\\" }),
              let url = URL(string: address), let host = url.host(percentEncoded: true), !host.isEmpty, !host.contains("%"),
              url.user == nil, url.password == nil,
              HTMLSafe.allows(address, schemes: HTMLSafe.linkSchemes) else { throw InvalidAddress() }
        let target = url.absoluteString.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
        let name = host.replacingOccurrences(of: "&", with: "&amp;")
        let label = embed ? "Open on \(name)" : name
        let link = "<a href=\"\(target)\">\(label)</a>"
        // These players need their own origin to initialize storage in an external viewer.
        let path = url.path(percentEncoded: true)
        let player = url.scheme?.lowercased() == "https" && url.port == nil
            && ((["www.youtube.com", "www.youtube-nocookie.com"].contains(host.lowercased()) && path.wholeMatch(of: #/\/embed\/[a-zA-Z0-9_-]+/#) != nil)
                || (host.lowercased() == "player.vimeo.com" && path.wholeMatch(of: #/\/video\/[0-9]+/#) != nil))
        let sandbox = player ? "sandbox=\"allow-scripts allow-same-origin\"" : "sandbox"
        // The native renderer skips frames. Keep a working link alongside the embed.
        let source = embed ? "<div>\n<iframe src=\"\(target)\" title=\"Embedded content\" \(sandbox)></iframe>\n<p>\(link)</p>\n</div>"
            : "<blockquote><strong>\(link)</strong><br>\(target)</blockquote>"
        return .html(id: UUID(), source: source)
    }

    static let all: [SlashCommand] = {
        func style(_ style: BlockStyle, _ symbol: String, _ keywords: [String]) -> SlashCommand {
            SlashCommand(title: style.title, symbol: symbol, keywords: keywords) { $0.setStyle(style) }
        }
        func heading(_ level: Int, _ keywords: [String]) -> SlashCommand {
            SlashCommand(title: BlockStyle.heading(level).title, symbol: "", keywords: keywords, badge: ("H\(level)", max(9, 15.5 - CGFloat(level) * 1.5))) { $0.setStyle(.heading(level)) }
        }
        func insert(_ item: Insertable, _ keywords: [String]) -> SlashCommand {
            SlashCommand(title: item.title.replacingOccurrences(of: "…", with: ""), symbol: item.symbol, keywords: keywords) { $0.insert(item) }
        }
        func web(_ embed: Bool) -> SlashCommand {
            let name = embed ? "Embed" : "Bookmark"
            return SlashCommand(title: name + "…", symbol: embed ? "play.rectangle" : "bookmark", keywords: embed ? ["video", "iframe"] : ["card", "linkcard"], prompt: { _ in
                let hint = embed ? "Paste an embed URL. Hashbrown shows a link. The HTML includes a sandboxed frame." : "Paste a web address to make a link card."
                guard let block = Workspace.askName(name, hint: hint, placeholder: "https://", label: "Web address", button: "Insert", make: { try webBlock($0, embed: embed) }) else { return nil }
                return { if $0.insert([block]) != nil { $0.lineAfter() } }
            }) { _ in }
        }
        return [
            heading(1, ["h1", "title", "#"]),
            heading(2, ["h2", "##"]),
            heading(3, ["h3", "###"]),
            heading(4, ["h4", "####"]),
            heading(5, ["h5", "#####"]),
            heading(6, ["h6", "######"]),
            style(.bullets, "list.bullet", ["bullets", "list", "ul"]),
            style(.numbers, "list.number", ["numbers", "ol", "1"]),
            style(.tasks, "checklist", ["todo", "checkbox", "check"]),
            style(.quote, "text.quote", ["blockquote"]),
            insert(.image, ["picture", "photo", "img"]),
            SlashCommand(title: "Link…", symbol: "link", keywords: ["link", "url"], detail: "⌘K") { $0.makeLink() },
            file,
            web(false),
            web(true),
            SlashCommand(title: "New Page…", symbol: "doc.badge.plus", keywords: ["page", "newnote"], prompt: { page in
                var folder = page.baseURL
                if folder == nil {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.prompt = "Choose Folder"
                    guard panel.runModal() == .OK else { return nil }
                    folder = panel.url
                }
                guard let folder, let url = Workspace.askName("New page in “\(folder.lastPathComponent)”", hint: "Create a Markdown file and insert a link to it.", placeholder: "Untitled.md", label: "Page name", make: {
                    try Workspace.create(PageController.plannedCreatePath(for: $0), in: folder)
                }) else { return nil }
                FolderTrees.scanAll(containing: url)
                return { $0.insertLink(text: url.deletingPathExtension().lastPathComponent, target: $0.linkPath(to: url)) }
            }) { _ in },
            SlashCommand(title: "Today", symbol: "calendar", keywords: ["today"]) { $0.insertDate(Date()) },
            SlashCommand(title: "Date…", symbol: "calendar.badge.clock", keywords: ["date", "calendar"], prompt: { _ in
                let picker = NSDatePicker()
                picker.datePickerStyle = .clockAndCalendar
                picker.datePickerElements = .yearMonthDay
                picker.dateValue = Date()
                picker.sizeToFit()
                let alert = NSAlert()
                alert.messageText = "Insert date"
                alert.accessoryView = picker
                alert.addButton(withTitle: "Insert")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return nil }
                return { $0.insertDate(picker.dateValue) }
            }) { _ in },
            insert(.table, ["grid"]),
            insert(.code, ["pre", "snippet"]),
            insert(.diagram, ["mermaid", "chart", "flow"]),
            insert(.math, ["math", "mathblock", "latex", "equation"]),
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
    var query: String?
    /// The highlighted row, or nil when only explicit-pick rows are shown and the user hasn't arrowed to one.
    private var highlighted: Int? = 0 { didSet { needsDisplay = true } }
    var selected: Int? {
        get { highlighted }
        set { highlighted = newValue; revealSelection() }
    }
    var theme: HBTheme = .paper
    var onPick: ((Int) -> Void)?
    static let rowHeight = CommandListStyle.rowHeight
    static let width: CGFloat = 240
    var width = SlashList.width
    static let maxRows = 9
    override var isFlipped: Bool { true }

    /// How a row's room is shared between a file's name and its folder, each as wide as it would draw whole. A
    /// name is never cut for its folder: two that differ only near their end read the same (the second and third
    /// reviews, 2026-12). Only a name too long for the row that another row has too (`twin`) leaves its folder up
    /// to a third of it: the folder is then all that tells the two apart (the first review).
    // shortcut: a name that fits with 40 points or less to spare shows no folder, as before; cut the name in its
    // middle if two such names in different folders are ever mixed up.
    static func share(title: CGFloat, detail: CGFloat?, room: CGFloat, twin: Bool) -> (title: CGFloat, detail: CGFloat) {
        let whole = ceil(title)
        guard let detail else { return (min(whole, room), 0) }
        if whole <= room { return room - whole > 40 ? (whole, room - whole - 8) : (whole, 0) }
        guard twin else { return (room, 0) }
        let width = room - 8 - min(ceil(detail), floor(room / 3))
        return (width, room - width - 8)
    }

    /// Rows in view: all of them up to nine; past that nine and a half, so the half row says there are more.
    var capacity = CGFloat(maxRows) + 0.5 { didSet { if capacity != oldValue { revealSelection() } } }
    private var rowsInView: CGFloat { min(capacity, CGFloat(commands.count)) }
    private(set) var offset: CGFloat = 0

    private func revealSelection() {
        offset = min(offset, CGFloat(commands.count) - rowsInView)
        if let selected, commands.indices.contains(selected) {
            offset = min(CGFloat(selected), max(offset, CGFloat(selected + 1) - rowsInView))
        }
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        guard CGFloat(commands.count) > rowsInView else { return }
        let delta = event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? Self.rowHeight : 1)
        offset = min(max(0, offset - delta), CGFloat(commands.count) - rowsInView)
        if let row = row(at: event), !commands[row].explicitPick {
            highlighted = row
        } else if let selected, CGFloat(selected) < offset || CGFloat(selected + 1) > offset + rowsInView {
            let nearest = CGFloat(selected) < offset ? Int(ceil(offset)) : Int(floor(offset + rowsInView)) - 1
            self.selected = commands[nearest].explicitPick ? nil : nearest
        }
        needsDisplay = true
    }

    var listSize: NSSize {
        NSSize(width: width, height: rowsInView * Self.rowHeight + 8)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .cursorUpdate], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel("Blocks matching what you typed after the slash")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityValue() -> Any? {
        selected.flatMap { commands.indices.contains($0) ? [commands[$0].title, commands[$0].detail].compactMap { $0 }.joined(separator: ", ") : nil }
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = SafePath.rounded(bounds.insetBy(dx: 0.5, dy: 0.5), radius: CommandListStyle.panelRadius)
        theme.codeBackground.setFill()
        box.fill()
        theme.tableLine.setStroke()
        box.stroke()
        let inside = bounds.insetBy(dx: 0, dy: 4)
        NSGraphicsContext.saveGraphicsState()
        box.addClip()
        NSBezierPath(rect: inside).addClip()
        let firstRow = Int(offset.rounded(.down))
        for index in firstRow..<min(commands.count, firstRow + Self.maxRows + 2) {
            let frame = NSRect(x: 4, y: 4 + (CGFloat(index) - offset) * Self.rowHeight, width: bounds.width - 8, height: Self.rowHeight)
            let on = index == selected
            if on {
                theme.primary.setFill()
                SafePath.rounded(frame, radius: CommandListStyle.rowRadius).fill()
            }
            let ink = on ? theme.commandInk : theme.ink
            let symbol = on ? ink : theme.accent
            if let badge = commands[index].badge {
                let text = NSAttributedString(string: badge.text, attributes: [.font: NSFont.systemFont(ofSize: badge.size, weight: .bold), .foregroundColor: symbol])
                let size = text.size()
                text.draw(at: NSPoint(x: frame.minX + 8 + (18 - size.width) / 2, y: frame.midY - size.height / 2))
            } else {
                // Heavier on the accent, where a thin glyph faded into the fill.
                let config = NSImage.SymbolConfiguration(pointSize: 13, weight: on ? .semibold : .regular).applying(NSImage.SymbolConfiguration(paletteColors: [symbol]))
                if let icon = NSImage(systemSymbolName: commands[index].symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                    icon.draw(in: NSRect(x: frame.minX + 8 + (18 - icon.size.width) / 2, y: frame.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height))
                }
            }
            // A name too long for the row loses its end; the folder after it loses its start, so the nearest
            // folders show (whole paths as titles were all cut before the file's name: the owner, 2026-12-09).
            func text(_ string: String, _ color: NSColor, font: NSFont, cut: NSLineBreakMode) -> NSAttributedString {
                let style = NSMutableParagraphStyle()
                style.lineBreakMode = cut
                return NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
            }
            let title = text(commands[index].title, ink, font: .systemFont(ofSize: 13, weight: .medium), cut: .byTruncatingTail)
            let height = title.size().height
            let room = frame.maxX - 8 - (frame.minX + 34)
            let detail = commands[index].detail.map { text($0, on ? ink : theme.muted, font: .systemFont(ofSize: 12), cut: .byTruncatingHead) }
            let twin = commands.indices.contains { $0 != index && commands[$0].title == commands[index].title }
            let share = Self.share(title: title.size().width, detail: detail?.size().width, room: room, twin: twin)
            title.draw(in: NSRect(x: frame.minX + 34, y: frame.midY - height / 2, width: share.title, height: height))
            if let detail, share.detail > 0 {
                detail.draw(in: NSRect(x: frame.minX + 34 + share.title + 8, y: frame.midY - height / 2, width: share.detail, height: height))
            }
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

    private func row(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.insetBy(dx: 0, dy: 4).contains(point) else { return nil }
        let row = Int(((point.y - 4) / Self.rowHeight + offset).rounded(.down))
        return commands.indices.contains(row) ? row : nil
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.arrow.set()
        // Hover must neither scroll a partly visible row nor arm @'s Create action.
        guard let row = row(at: event), row != selected, !commands[row].explicitPick else { return }
        highlighted = row
    }

    override func mouseDown(with event: NSEvent) {
        if let row = row(at: event) { onPick?(row) }
    }
}

extension PageController {
    func insertDate(_ date: Date) {
        textView?.insertText(SlashCommand.dateText(date), replacementRange: selection)
    }

    /// A `/` was typed on an empty line, at `start`. What's typed after it narrows the list: `/h2`, `/table`.
    func beginSlash(at start: Int, trigger: Character = "/") {
        // Code is typed as it is: an @ in a code block listed the files, and Return put a link in the code.
        if case .code = currentStyle { return }
        if let storage = textView?.textStorage, start < storage.length, storage.attribute(HBKey.code, at: start, effectiveRange: nil) != nil { return }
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

    /// The path `@` Create and link makes for what was typed: always Markdown (`.md` unless the name already
    /// has a Markdown extension), keeping any folder path typed before it.
    static func plannedCreatePath(for typed: String) -> String {
        let parts = typed.split(separator: "/").map(String.init)
        guard let last = parts.last else { return typed }
        let file = (last == "." || last == ".." || FilePrep.detect(filename: last).isMarkdown) ? last : last + ".md"
        return (parts.dropLast() + [file]).joined(separator: "/")
    }

    /// `@`'s rows: this file's headings, then the Markdown files a link can point at (the Link dialog's), each
    /// writing a plain relative link as that dialog does. On a saved page, when no file is named exactly what was
    /// typed, the last row offers to create it beside this page and link to it.
    func atRows(_ query: String) -> [SlashCommand] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = query.lowercased()
        func hit(_ text: String) -> Bool { lower.isEmpty || text.lowercased().contains(lower) }
        var rows = headings.filter { hit($0.title) }.map { heading in
            SlashCommand(title: heading.title, symbol: "number", keywords: []) { $0.insertLink(text: heading.title, target: "#" + LinkCheck.slug(heading.title)) }
        }
        // A file's row is its name, then its folder: files whose name has what was typed, then those whose path has.
        let targets = linkTargets()
        var inPath: [SlashCommand] = []
        for file in targets where file != fileURL?.standardizedFileURL && rows.count < 60 {
            let path = linkPath(to: file)
            let shown = path.removingPercentEncoding ?? path
            // The whole path counts too: someone who types it from the root finds the file on a saved page as well.
            guard hit(shown) || hit(file.path) else { continue }
            let name = (shown as NSString).lastPathComponent
            let folder = (shown as NSString).deletingLastPathComponent
            let row = SlashCommand(title: name, symbol: "doc.text", keywords: [], detail: folder.isEmpty ? nil : folder) { $0.insertLink(text: file.deletingPathExtension().lastPathComponent, target: path) }
            if hit(name) { rows.append(row) } else if inPath.count < 60 { inPath.append(row) }
        }
        var result = rows + inPath.prefix(max(60 - rows.count, 0))
        if query.isEmpty {
            var chooser = SlashCommand.file
            chooser.explicitPick = true
            result.append(chooser)
        }
        if fileURL != nil, let base = baseURL, !trimmed.isEmpty, !trimmed.hasPrefix("/"), !trimmed.hasSuffix("/") {
            let planned = Self.plannedCreatePath(for: trimmed)
            let plannedLower = planned.lowercased()
            let hasSlash = trimmed.contains("/")
            let hasExact = targets.contains { file in
                let raw = linkPath(to: file)
                let path = (raw.removingPercentEncoding ?? raw).lowercased()
                return path == plannedLower || (!hasSlash && file.lastPathComponent.lowercased() == plannedLower)
            } || {
                let parts = planned.split(separator: "/").map(String.init)
                guard !parts.isEmpty, !parts.contains("."), !parts.contains("..") else { return false }
                let candidate = parts.dropLast().reduce(base) { $0.appendingPathComponent($1, isDirectory: true) }
                    .appendingPathComponent(parts.last!, isDirectory: false)
                return FileManager.default.fileExists(atPath: candidate.path)
            }()
            if !hasExact {
                var created: URL?
                result.append(SlashCommand(
                    title: "Create “\(planned)”",
                    symbol: "doc.badge.plus",
                    keywords: [],
                    prepare: { page in
                        guard let base = page.baseURL else { return "Save this page first." }
                        do {
                            let made = try Workspace.create(planned, in: base)
                            created = made
                            FolderTrees.scanAll(containing: made)
                            return nil
                        } catch let error as CocoaError where error.code == .fileWriteInvalidFileName {
                            return "Can’t create “\(planned)”: invalid file name"
                        } catch let error as CocoaError where error.code == .fileWriteFileExists {
                            return "“\(planned)” already exists"
                        } catch {
                            return error.localizedDescription
                        }
                    },
                    explicitPick: true,
                    run: { page in
                        guard let made = created else { return }
                        page.insertLink(text: made.deletingPathExtension().lastPathComponent, target: page.linkPath(to: made))
                    }
                ))
            }
        }
        return result
    }

    /// What's typed after the slash so far, or nil once the caret has left it or a space has ended it.
    private var slashQuery: String? {
        guard let start = slashStart, let textView, let storage = textView.textStorage else { return nil }
        let selection = textView.selectedRange()
        guard editing, selection.length == 0, selection.location > start, selection.location <= storage.length else { return nil }
        let typed = (storage.string as NSString).substring(with: NSRange(location: start, length: selection.location - start))
        // A path after an @ runs long: at 40 the list went as the owner typed one (2026-12-09).
        // A space may be part of a file's or a folder's name after an @, though not the first thing after it:
        // `updateSlash` closes the list once no heading or file has what's typed.
        let spaces = slashTrigger == "@" && typed.dropFirst().first != " "
        guard typed.first == slashTrigger, !typed.contains(where: { ($0.isWhitespace && !(spaces && $0 == " ")) || $0.isNewline || $0 == "\u{FFFC}" }),
              typed.count <= (slashTrigger == "@" ? 200 : 40) else { return nil }
        return String(typed.dropFirst())
    }

    /// Called after every edit and caret move while a slash is open: shows the matches, or closes the list.
    func updateSlash() {
        guard slashStart != nil else { return }
        guard let query = slashQuery, let textView else {
            endSlash()
            return
        }
        let matches = slashTrigger == "@" ? atRows(query) : SlashCommand.matching(query)
        // "@Meeting notes" finds its file (the list closed at the space: the review, 2026-12-09); "@sam said" is
        // only words, so a space with no heading or file left to pick ends the @, Create or not.
        if query.contains(" "), matches.allSatisfy(\.explicitPick) {
            endSlash()
            return
        }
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
        list.setAccessibilityLabel(slashTrigger == "@" ? "Headings and files matching what you typed after the @" : "Blocks matching what you typed after the slash")
        let changed = list.query != query || !list.commands.elementsEqual(matches) {
            $0.title == $1.title && $0.detail == $1.detail && $0.explicitPick == $1.explicitPick
        }
        list.query = query
        list.commands = matches
        if changed { list.selected = matches.firstIndex { !$0.explicitPick } }
        list.isHidden = false
        placeSlash()
    }

    /// Resizing a pane moves the caret without changing the query. Avoid a file search on every resize.
    func placeSlash() {
        guard let list = slashList, !list.isHidden, let start = slashStart, let textView,
              start < (textView.textStorage?.length ?? 0), let layout = textView.layoutManager, let container = textView.textContainer else { return }
        list.width = min(slashTrigger == "@" ? 340 : SlashList.width, max(140, textView.bounds.width - 16))
        // Under the slash, or above it when the window ends first.
        let line = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: NSRange(location: start, length: 1), actualCharacterRange: nil), in: container)
            .offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
        // Under the last line of what's typed: a long path after an @ wraps, and the list lay over its second line
        // (seen on the test Mac, 2026-12-09).
        let typed = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: NSRange(location: start, length: max(textView.selectedRange().location - start, 1)), actualCharacterRange: nil), in: container)
            .offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
        let below = typed.maxY + 4
        let aboveRoom = line.minY - 4 - textView.visibleRect.minY
        let belowRoom = textView.visibleRect.maxY - below
        list.capacity = min(CGFloat(SlashList.maxRows) + 0.5, max(2, (max(aboveRoom, belowRoom) - 8) / SlashList.rowHeight))
        let size = list.listSize
        let fits = belowRoom >= size.height || belowRoom >= aboveRoom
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
        case #selector(NSResponder.moveDown(_:)):
            list.selected = list.selected.map { ($0 + 1) % list.commands.count } ?? 0
        case #selector(NSResponder.moveUp(_:)):
            list.selected = list.selected.map { ($0 + list.commands.count - 1) % list.commands.count } ?? (list.commands.count - 1)
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)):
            guard let selected = list.selected else {
                endSlash()
                return false
            }
            pickSlash(selected)
        case #selector(NSResponder.cancelOperation(_:)):
            endSlash()
        default:
            return false
        }
        return true
    }

    /// Takes the slash and what was typed after it off the page, then makes the block. One undo step.
    private func pickSlash(_ index: Int) {
        guard let start = slashStart, let list = slashList, list.commands.indices.contains(index),
              let textView, let storage = textView.textStorage else { return }
        let command = list.commands[index]
        let action: SlashCommand.Action
        if let prompt = command.prompt {
            let query = slashQuery
            guard let picked = prompt(self), self.slashList === list, slashQuery == query, query != nil else { return }
            action = picked
        } else { action = command.run }
        if let problem = command.prepare?(self) {
            list.commands = [SlashCommand(title: problem, symbol: "exclamationmark.triangle", keywords: [], prepare: { _ in problem }, explicitPick: true) { _ in }]
            list.selected = nil
            list.isHidden = false
            list.frame.size = list.listSize
            return
        }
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
        action(self)
    }
}
