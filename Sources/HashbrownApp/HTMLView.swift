import AppKit

/// What every piece of an HTML block shares: where its pictures are, how it's themed, and the way back to
/// the page for a link that's pressed or a picture that arrives.
@MainActor
final class HTMLContext {
    let baseURL: URL?
    let theme: HBTheme
    let zoom: CGFloat
    var onResize: () -> Void = {}
    var openLink: (Any) -> Bool = { _ in false }
    /// Folding sections are drawn open: the block's source is being edited, and all of it should show.
    var unfolded = false
    /// The block drawn, by its id, and how many of its `<details>` are made so far: together they name each one.
    var block = ""
    var detailsMade = 0
    /// Each `<details>` opened or closed by hand, by block and place, for the next time its block is drawn.
    /// shortcut: kept for the app's run and never trimmed; it holds a flag per details toggled, so it stays small.
    @MainActor static var leftOpen: [String: Bool] = [:]

    init(baseURL: URL?, theme: HBTheme, zoom: CGFloat) {
        self.baseURL = baseURL
        self.theme = theme
        self.zoom = zoom
    }
}

/// A piece of an HTML block: it sizes itself for a width and says how tall that made it.
@MainActor
protocol HTMLPiece: NSView {
    func layout(width: CGFloat) -> CGFloat
}

/// A block of raw HTML on the page, drawn from what HTMLContent makes of it. Its source is the block's, kept
/// as written. While the page is being edited, a click opens that source in an editor under the drawing,
/// which follows what's typed. The document takes each keystroke as typed, so a save finds it; Apply reads it
/// as the file would be read, and Cancel puts the source back as it was.
final class HTMLBlockView: NSView, PageWidget, FindableWidget, NSTextViewDelegate {
    let blockID: UUID
    var fittingHeight: CGFloat = 4
    /// Apply, with the source as edited.
    var onApply: ((String) -> Void)?
    /// Each keystroke in the source, and Cancel with the source as it was (`PageController.typedSource`).
    var onType: ((String) -> Void)?
    var onCancel: ((String) -> Void)?
    var canEdit: () -> Bool = { false }
    /// After Apply or Cancel: the page takes the keyboard back.
    var onClose: (() -> Void)?
    private let context: HTMLContext
    private var content: HTMLFlowView
    private var source: String
    private let editable: Bool
    private(set) var editing = false
    let editor = SourceEditor()
    private let editorScroll = NSScrollView()
    private let applyButton = NSButton()
    private let cancelButton = NSButton()
    override var isFlipped: Bool { true }

    init(blockID: UUID, source: String, baseURL: URL?, theme: HBTheme, zoom: CGFloat, editable: Bool = false, onResize: @escaping () -> Void, openLink: @escaping (Any) -> Bool) {
        self.blockID = blockID
        self.source = source
        self.editable = editable
        context = HTMLContext(baseURL: baseURL, theme: theme, zoom: zoom)
        context.block = blockID.uuidString
        context.onResize = onResize
        context.openLink = openLink
        content = HTMLFlowView(HTMLContent.flow(source), context: context)
        super.init(frame: NSRect(x: 0, y: 0, width: 460, height: 4))
        addSubview(content)
        // A group with a name, around what it draws; it was an unnamed, unknown element (B8.3).
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("HTML block")
        guard editable else { return }
        toolTip = "Click to edit this HTML. ⌘↩ applies, Esc cancels."
        setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Edit HTML") { [weak self] in
            MainActor.assumeIsolated { self?.openEditor() ?? false }
        }])
        editor.font = Typography.font(12 * zoom, code: true)
        editor.isRichText = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.backgroundColor = theme.codeBackground
        editor.textColor = theme.ink
        editor.insertionPointColor = theme.accent
        editor.textContainerInset = NSSize(width: 6, height: 6)
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.delegate = self
        editor.onCommandReturn = { [weak self] in self?.apply() }
        editor.setAccessibilityLabel("HTML source")
        editorScroll.documentView = editor
        editorScroll.hasVerticalScroller = true
        editorScroll.drawsBackground = false
        editorScroll.wantsLayer = true
        editorScroll.layer?.cornerRadius = 6
        for (button, title, action) in [(applyButton, "Apply ⌘↩", #selector(apply)), (cancelButton, "Cancel", #selector(cancelClicked))] {
            button.title = title
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
            addSubview(button)
        }
        addSubview(editorScroll)
        [editorScroll, applyButton, cancelButton].forEach { $0.isHidden = true }
    }
    required init?(coder: NSCoder) { fatalError() }

    func layout(width: CGFloat) {
        // HTML that draws nothing (a comment) still has a place on the page, a thin one.
        let drawn = max(4, content.layout(width: width))
        fittingHeight = drawn
        if editing {
            // Under the drawing: the source, as tall as its lines up to a limit, then the buttons.
            let line = ceil((editor.font ?? .systemFont(ofSize: 12)).boundingRectForFont.height)
            let lines = CGFloat(editor.string.components(separatedBy: "\n").count)
            let box = min(max(lines * line + 14, 64), 280)
            editorScroll.frame = NSRect(x: 0, y: drawn + 8, width: width, height: box)
            applyButton.frame = NSRect(x: width - 104, y: drawn + box + 16, width: 100, height: 24)
            cancelButton.frame = NSRect(x: width - 192, y: drawn + box + 16, width: 84, height: 24)
            fittingHeight = drawn + box + 48
        }
        frame.size = NSSize(width: width, height: fittingHeight)
    }

    // MARK: Editing the source

    /// While the page is being edited a click anywhere on the block is for its source, not for the link or
    /// the text under the pointer. A folding section's summary still folds.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard editable, !editing, let hit, !(hit is NSButton) else { return hit }
        return self
    }

    override func resetCursorRects() {
        if editable, !editing { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) {
        guard editable, !editing else { return super.mouseDown(with: event) }
        // A click on a picture opens the source with that picture's tag selected.
        var under = superview.flatMap { super.hitTest($0.convert(event.locationInWindow, from: nil)) }
        while let view = under, !(view is HTMLPictureView), view !== self { under = view.superview }
        openEditor(selecting: (under as? HTMLPictureView).flatMap(tag(of:)))
    }

    /// Where a drawn picture's `<img>` tag is in the source: the tag naming its file, and among several that
    /// do, the one in the same place in reading order.
    private func tag(of picture: HTMLPictureView) -> NSRange? {
        let text = source as NSString
        guard let pattern = try? NSRegularExpression(pattern: "<img\\b[^>]*>", options: [.caseInsensitive]) else { return nil }
        let named = pattern.matches(in: source, range: NSRange(location: 0, length: text.length)).map(\.range)
            .filter { text.substring(with: $0).contains(picture.picture.source) }
        func pictures(in view: NSView) -> [HTMLPictureView] { view.subviews.flatMap { ($0 as? HTMLPictureView).map { [$0] } ?? pictures(in: $0) } }
        let same = pictures(in: content).filter { $0.picture.source == picture.picture.source }
        guard let place = same.firstIndex(where: { $0 === picture }), named.count == same.count || place == 0 else { return named.first }
        return named.indices.contains(place) ? named[place] : named.first
    }

    /// Opens the source under the drawing. A click, the Edit HTML command and VoiceOver all come here.
    @discardableResult
    func openEditor(selecting range: NSRange? = nil) -> Bool {
        guard editable, !editing, canEdit() else { return false }
        editor.string = source
        editorUndo.removeAllActions()
        setEditing(true)
        window?.makeFirstResponder(editor)
        if let range, NSMaxRange(range) <= (source as NSString).length {
            editor.setSelectedRange(range)
            editor.scrollRangeToVisible(range)
        }
        return true
    }

    /// Opens with some of the source selected, by its text: a template's placeholder, ready to type over.
    func openEditor(selecting text: String) {
        let found = (source as NSString).range(of: text)
        openEditor(selecting: found.location == NSNotFound ? nil : found)
    }

    /// Draws `text` as the page would on Apply. While editing, folding sections are drawn open.
    private func draw(_ text: String) {
        content.removeFromSuperview()
        // Counted from the first again: each details is named by its place, and a count running on named them anew.
        context.detailsMade = 0
        content = HTMLFlowView(editing ? HTMLContent.flow(blocks: MarkdownParser.parse(text)) : HTMLContent.flow(text), context: context)
        addSubview(content, positioned: .below, relativeTo: editorScroll)
        let before = fittingHeight
        layout(width: bounds.width)
        if fittingHeight != before { context.onResize() }
    }

    private func setEditing(_ on: Bool) {
        editing = on
        context.unfolded = on
        [editorScroll, applyButton, cancelButton].forEach { $0.isHidden = !on }
        draw(on ? editor.string : source)
        window?.invalidateCursorRects(for: self)
        context.onResize()
    }

    func textDidChange(_ notification: Notification) {
        guard editing else { return }
        draw(editor.string)
        onType?(editor.string)
    }

    /// Typing in the source has its own undo, apart from the page's: the page's history gets one step for the edit.
    private let editorUndo = UndoManager()
    func undoManager(for view: NSTextView) -> UndoManager? { editorUndo }

    @objc func apply() {
        guard editing else { return }
        let text = editor.string
        let changed = text != source
        if changed { source = text }
        setEditing(false)
        // Typed back to what it was, it's no edit: as Cancel.
        if changed { onApply?(text) } else { onCancel?(source) }
        onClose?()
    }

    @objc private func cancelClicked() { cancel() }

    func cancel() {
        guard editing else { return }
        setEditing(false)
        onCancel?(source)
        onClose?()
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)), NSApp.currentEvent?.modifierFlags.contains(.command) == true {
            apply()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancel()
            return true
        }
        return false
    }

    // MARK: Find

    private var matches: [(field: LinkField, ranges: [NSRange])] = []

    func find(_ query: String, options: TextSearch.Options) -> Int {
        matches = content.fields.compactMap { field in
            let ranges = TextSearch.ranges(of: query, in: field.base.string, options: options)
            return ranges.isEmpty ? nil : (field, ranges)
        }
        return matches.map(\.ranges.count).reduce(0, +)
    }

    /// The field holding match number `match`, and the match's place among that field's own.
    private func place(of match: Int) -> (field: LinkField, index: Int)? {
        var before = 0
        for entry in matches {
            if match < before + entry.ranges.count { return (entry.field, match - before) }
            before += entry.ranges.count
        }
        return nil
    }

    func highlightMatches(current: Int?) {
        let shown = current.flatMap(place)
        for entry in matches {
            entry.field.highlight(entry.ranges, current: shown?.field === entry.field ? shown?.index : nil, theme: context.theme)
        }
    }

    func clearMatches() {
        matches.forEach { $0.field.clearHighlight() }
        matches = []
    }

    func reveal(_ match: Int) -> NSRect {
        guard let found = place(of: match) else { return bounds }
        return convert(found.field.bounds, from: found.field)
    }
}

/// Pieces of HTML one under another: text, rows of pictures, tables, folding sections, lists.
final class HTMLFlowView: NSView, HTMLPiece {
    private let pieces: [any HTMLPiece]
    private let gap: CGFloat
    override var isFlipped: Bool { true }

    init(_ flow: [HTMLFlow], context: HTMLContext, bold: Bool = false) {
        gap = 8 * context.zoom
        pieces = flow.map { item -> any HTMLPiece in
            switch item {
            case .text(let runs, let align, let heading):
                return HTMLTextPiece(runs, align: align, heading: heading, bold: bold, context: context)
            case .pictures(let pictures, let align):
                return HTMLPicturesPiece(pictures, align: align, context: context)
            case .table(let rows, _):
                return HTMLTablePiece(rows, context: context)
            case .details(let summary, let body, let open):
                return HTMLDetailsPiece(summary: summary, body: body, open: open, context: context)
            case .list(let items, let ordered):
                return HTMLListPiece(items, ordered: ordered, context: context)
            case .quote(let inner):
                return HTMLIndentPiece(HTMLFlowView(inner, context: context), bar: context.theme.quoteBar, zoom: context.zoom)
            case .code(let text):
                return HTMLCodePiece(text, context: context)
            case .rule:
                return HTMLRulePiece(theme: context.theme)
            }
        }
        super.init(frame: .zero)
        pieces.forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    func layout(width: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        for (index, piece) in pieces.enumerated() {
            if index > 0 { y += gap }
            let height = piece.layout(width: width)
            piece.frame = NSRect(x: 0, y: y, width: width, height: height)
            y += height
        }
        frame.size = NSSize(width: width, height: y)
        return y
    }

    /// Every field of text in here, in reading order, for Find.
    var fields: [LinkField] {
        pieces.flatMap { piece -> [LinkField] in
            if let text = piece as? HTMLTextPiece { return [text.field] }
            return piece.subviews.flatMap { ($0 as? HTMLFlowView)?.fields ?? [] }
        }
    }
}

/// A paragraph or heading of HTML text, with its links.
final class HTMLTextPiece: NSView, HTMLPiece {
    let field = LinkField(labelWithString: "")
    override var isFlipped: Bool { true }

    init(_ runs: [HTMLRun], align: Align?, heading: Int, bold: Bool, context: HTMLContext) {
        super.init(frame: .zero)
        let size = heading == 0 ? Typography.body(context.zoom) : Typography.heading(heading, zoom: context.zoom)
        let ink = Typography.current.color(heading, theme: context.theme)
        field.showLinks(HTMLDrawing.attributed(runs, size: size, bold: bold || heading > 0, theme: context.theme, align: align, ink: ink) {
            Typography.font($0, level: heading, bold: $1, italic: $2, code: $3, theme: context.theme)
        })
        field.openLink = { [weak context] link in context?.openLink(link) ?? false }
        if heading > 0 { field.setAccessibilityRole(.staticText); field.setAccessibilityRoleDescription("heading level \(heading)") }
        addSubview(field)
    }
    required init?(coder: NSCoder) { fatalError() }

    func layout(width: CGFloat) -> CGFloat {
        let height = ceil(field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? 0)
        field.frame = NSRect(x: 0, y: 0, width: width, height: height)
        return height
    }

    override func accessibilityChildren() -> [Any]? {
        field.linkElements.forEach { $0.setAccessibilityParent(self) }
        return [field] + field.linkElements
    }
}

/// One picture from HTML: a file beside the page, or one from the web if web images are on.
final class HTMLPictureView: NSView {
    let picture: HTMLPicture
    private let context: HTMLContext
    private var image: NSImage?
    private var note = NSAttributedString()
    private var task: URLSessionTask?
    override var isFlipped: Bool { true }

    init(_ picture: HTMLPicture, context: HTMLContext) {
        self.picture = picture
        self.context = context
        super.init(frame: .zero)
        let source = picture.source(dark: context.theme.isDark)
        var why = "Image not found"
        if source.hasPrefix("http://") || source.hasPrefix("https://"), let remote = URL(string: source) {
            // The setting first, as in ImageBlockView: off hides a picture fetched earlier too.
            if AppState.shared.remoteImages, let cached = ImageBlockView.cache.object(forKey: remote as NSURL) {
                image = cached
            } else if AppState.shared.remoteImages {
                why = "Loading"
                task = ImageDownloads.shared.load(remote) { [weak self] loaded in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if let loaded { ImageBlockView.cache.setObject(loaded, forKey: remote as NSURL) }
                        self.image = loaded
                        self.setNote("Image not found")
                        self.needsDisplay = true
                        self.context.onResize()
                    }
                }
            } else {
                why = "Web image, not loaded"
                toolTip = "Web images are off in Settings."
            }
        } else {
            // Spaces and brackets in an address are percent-encoded; the file's own name isn't.
            image = NSImage(contentsOf: URL(fileURLWithPath: source.removingPercentEncoding ?? source, relativeTo: context.baseURL).standardizedFileURL)
        }
        setNote(why)
        setAccessibilityElement(true)
        setAccessibilityRole(picture.link == nil ? .image : .link)
        setAccessibilityLabel(picture.alt.isEmpty ? "Image" : picture.alt)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { task?.cancel() }

    private func setNote(_ why: String) {
        note = NSAttributedString(string: picture.alt.isEmpty ? why : "\(why): \(picture.alt)", attributes: [
            .font: NSFontManager.shared.convert(NSFont.systemFont(ofSize: 13 * context.zoom), toHaveTrait: .italicFontMask),
            .foregroundColor: context.theme.muted
        ])
    }

    /// The size to draw at in a space `width` wide. Without the picture, its note's size.
    func size(within width: CGFloat) -> CGSize {
        guard let image, image.size.width > 0 else {
            let bounds = note.boundingRect(with: NSSize(width: width, height: 10_000), options: [.usesLineFragmentOrigin])
            return CGSize(width: min(width, ceil(bounds.width) + 2), height: ceil(bounds.height) + 2)
        }
        return Self.size(of: picture, image: image, zoom: context.zoom, within: width)
    }

    static func size(of picture: HTMLPicture, image: NSImage, zoom: CGFloat, within width: CGFloat) -> CGSize {
        var scaled = picture
        // Sizes in HTML are for a page at its own size; a zoomed page scales them with its text.
        if case .points(let points)? = picture.width { scaled.width = .points(points * zoom) }
        if case .points(let points)? = picture.height { scaled.height = .points(points * zoom) }
        let natural = picture.width == nil && picture.height == nil ? CGSize(width: image.size.width * zoom, height: image.size.height * zoom) : image.size
        return HTMLDrawing.size(of: scaled, natural: natural, within: width)
    }

    /// A picture that can be had at once: a file beside the page, or a web picture already fetched.
    /// shortcut: a web picture in a sentence isn't fetched for it, so until something else on the page has
    /// fetched it its tag shows as typed; fetch here and redraw the block if that's missed.
    static func ready(_ source: String, baseURL: URL?) -> NSImage? {
        let image: NSImage?
        if source.hasPrefix("http://") || source.hasPrefix("https://") {
            image = URL(string: source).flatMap { ImageBlockView.cache.object(forKey: $0 as NSURL) }
        } else {
            image = NSImage(contentsOf: URL(fileURLWithPath: source.removingPercentEncoding ?? source, relativeTo: baseURL).standardizedFileURL)
        }
        return (image?.size.width ?? 0) > 0 ? image : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        if let image {
            image.draw(in: bounds, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        } else {
            note.draw(with: bounds, options: [.usesLineFragmentOrigin])
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let link = picture.link, context.openLink(link) else { return super.mouseDown(with: event) }
    }

    override func accessibilityPerformPress() -> Bool {
        picture.link.map { context.openLink($0) } ?? false
    }

    override func resetCursorRects() {
        if picture.link != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }
}

/// Pictures side by side, wrapping, set left, centered or right.
final class HTMLPicturesPiece: NSView, HTMLPiece {
    private let views: [HTMLPictureView]
    private let align: Align?
    private let gap: CGFloat
    override var isFlipped: Bool { true }

    init(_ pictures: [HTMLPicture], align: Align?, context: HTMLContext) {
        views = pictures.map { HTMLPictureView($0, context: context) }
        self.align = align
        gap = 8 * context.zoom
        super.init(frame: .zero)
        views.forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    func layout(width: CGFloat) -> CGFloat {
        let (frames, height) = HTMLDrawing.rows(views.map { $0.size(within: width) }, width: width, align: align, gap: gap)
        for (view, frame) in zip(views, frames) {
            view.frame = frame
            view.needsDisplay = true
        }
        return height
    }
}

/// An HTML table: each cell holds its own pieces, in the column its row gives it.
final class HTMLTablePiece: NSView, HTMLPiece {
    private let rows: [[(cell: HTMLCell, view: HTMLFlowView)]]
    private let spec: [[HTMLCell]]
    private let theme: HBTheme
    private let pad: CGFloat
    private var lines: [NSRect] = []
    override var isFlipped: Bool { true }

    init(_ rows: [[HTMLCell]], context: HTMLContext) {
        spec = rows
        theme = context.theme
        pad = 10 * context.zoom
        self.rows = rows.map { $0.map { ($0, HTMLFlowView($0.flow, context: context, bold: $0.header)) } }
        super.init(frame: .zero)
        self.rows.joined().forEach { addSubview($0.view) }
        setAccessibilityElement(true)
        setAccessibilityRole(.table)
    }
    required init?(coder: NSCoder) { fatalError() }

    func layout(width: CGFloat) -> CGFloat {
        let columns = HTMLDrawing.columns(spec, width: width)
        lines = []
        var y: CGFloat = 0
        for row in rows {
            var placed: [(view: HTMLFlowView, top: Bool, x: CGFloat, width: CGFloat, height: CGFloat)] = []
            var column = 0
            var x: CGFloat = 0
            for (cell, view) in row {
                let wide = columns[min(column, columns.count)..<min(column + cell.span, columns.count)].reduce(0, +)
                placed.append((view, cell.top, x, wide, view.layout(width: max(10, wide - pad * 2))))
                x += wide
                column += cell.span
            }
            let height = (placed.map(\.height).max() ?? 0) + pad * 2
            for cell in placed {
                // A cell's content sits in the middle of its row unless the cell says top.
                let offset = cell.top ? 0 : (height - pad * 2 - cell.height) / 2
                cell.view.frame.origin = NSPoint(x: cell.x + pad, y: y + pad + offset)
                lines.append(NSRect(x: cell.x, y: y, width: cell.width, height: height))
            }
            y += height
        }
        needsDisplay = true
        return y
    }

    override func draw(_ dirtyRect: NSRect) {
        theme.rule.setStroke()
        for cell in lines {
            let path = NSBezierPath(rect: cell.insetBy(dx: 0.5, dy: 0.5))
            path.lineWidth = 1
            path.stroke()
        }
    }
}

/// `<details>`: its summary, and what it folds away until the summary is pressed.
final class HTMLDetailsPiece: NSView, HTMLPiece {
    private let button = NSButton()
    private let body: HTMLFlowView
    private let summary: String
    private let context: HTMLContext
    private var open: Bool
    override var isFlipped: Bool { true }

    /// Its block and its place among the block's details, for what it was left as by hand.
    private let key: String

    init(summary: [HTMLRun], body: [HTMLFlow], open: Bool, context: HTMLContext) {
        self.summary = summary.map(\.text).joined()
        self.body = HTMLFlowView(body, context: context)
        key = "\(context.block)#\(context.detailsMade)"
        context.detailsMade += 1
        // As it was left by hand, when its block is drawn again (Edit, zoom and a theme all draw the page again, and it
        // closed itself), else as the file has it.
        self.open = context.unfolded || (HTMLContext.leftOpen[key] ?? open)
        self.context = context
        super.init(frame: .zero)
        button.isBordered = false
        button.alignment = .left
        button.target = self
        button.action = #selector(toggle)
        addSubview(button)
        addSubview(self.body)
        show()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func show() {
        button.attributedTitle = NSAttributedString(string: (open ? "▾ " : "▸ ") + summary, attributes: [
            .font: Typography.font(Typography.body(context.zoom), bold: true, theme: context.theme), .foregroundColor: context.theme.ink
        ])
        // On the cell too: it's what an assistive app is handed, and it was read with no name (B8.3).
        button.setAccessibilityLabel(summary)
        button.setAccessibilityValue(open ? "expanded" : "collapsed")
        button.cell?.setAccessibilityLabel(summary)
        button.cell?.setAccessibilityValue(open ? "expanded" : "collapsed")
        body.isHidden = !open
    }

    @objc private func toggle() {
        open.toggle()
        if !context.block.isEmpty { HTMLContext.leftOpen[key] = open }
        show()
        context.onResize()
    }

    func layout(width: CGFloat) -> CGFloat {
        let line = ceil(button.attributedTitle.size().height) + 4
        button.frame = NSRect(x: 0, y: 0, width: width, height: line)
        guard open else { return line }
        let indent = 16 * context.zoom
        let height = body.layout(width: max(10, width - indent))
        body.frame.origin = NSPoint(x: indent, y: line + 4)
        return line + 4 + height
    }
}

/// A list from HTML: each item's pieces beside its bullet or number.
final class HTMLListPiece: NSView, HTMLPiece {
    private let items: [(mark: NSTextField, body: HTMLFlowView)]
    private let indent: CGFloat
    override var isFlipped: Bool { true }

    init(_ items: [[HTMLFlow]], ordered: Bool, context: HTMLContext) {
        indent = 24 * context.zoom
        self.items = items.enumerated().map { index, item in
            let mark = NSTextField(labelWithString: ordered ? "\(index + 1)." : "•")
            mark.font = Typography.font(Typography.body(context.zoom), theme: context.theme)
            mark.textColor = context.theme.muted
            return (mark, HTMLFlowView(item, context: context))
        }
        super.init(frame: .zero)
        for item in self.items {
            addSubview(item.mark)
            addSubview(item.body)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func layout(width: CGFloat) -> CGFloat {
        var y: CGFloat = 0
        for (index, item) in items.enumerated() {
            if index > 0 { y += 4 }
            item.mark.sizeToFit()
            item.mark.frame.origin = NSPoint(x: 0, y: y)
            let height = max(item.mark.frame.height, item.body.layout(width: max(10, width - indent)))
            item.body.frame.origin = NSPoint(x: indent, y: y)
            y += height
        }
        return y
    }
}

/// Pieces set in from the left with a bar beside them: a quote.
final class HTMLIndentPiece: NSView, HTMLPiece {
    private let body: HTMLFlowView
    private let bar: NSColor
    private let indent: CGFloat
    override var isFlipped: Bool { true }

    init(_ body: HTMLFlowView, bar: NSColor, zoom: CGFloat) {
        self.body = body
        self.bar = bar
        indent = 16 * zoom
        super.init(frame: .zero)
        addSubview(body)
    }
    required init?(coder: NSCoder) { fatalError() }

    func layout(width: CGFloat) -> CGFloat {
        let height = body.layout(width: max(10, width - indent))
        body.frame.origin = NSPoint(x: indent, y: 0)
        needsDisplay = true
        return height
    }

    override func draw(_ dirtyRect: NSRect) {
        bar.setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: 3, height: bounds.height), xRadius: 1.5, yRadius: 1.5).fill()
    }
}

/// `<pre>`: text as written, in the code font on the code background.
final class HTMLCodePiece: NSView, HTMLPiece {
    private let label: NSTextField
    private let fill: NSColor
    private let pad: CGFloat
    override var isFlipped: Bool { true }

    init(_ text: String, context: HTMLContext) {
        label = NSTextField(wrappingLabelWithString: text)
        label.font = Typography.font(Typography.code(context.zoom), code: true)
        label.textColor = context.theme.codeInk
        label.isSelectable = true
        fill = context.theme.codeBackground
        pad = 10 * context.zoom
        super.init(frame: .zero)
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    func layout(width: CGFloat) -> CGFloat {
        let inner = max(10, width - pad * 2)
        let height = ceil(label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: inner, height: .greatestFiniteMagnitude)).height ?? 0)
        label.frame = NSRect(x: pad, y: pad, width: inner, height: height)
        needsDisplay = true
        return height + pad * 2
    }

    override func draw(_ dirtyRect: NSRect) {
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
}

final class HTMLRulePiece: NSView, HTMLPiece {
    private let theme: HBTheme
    init(theme: HBTheme) {
        self.theme = theme
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    func layout(width: CGFloat) -> CGFloat { 13 }
    override func draw(_ dirtyRect: NSRect) {
        theme.rule.setFill()
        NSRect(x: 0, y: bounds.midY - 0.5, width: bounds.width, height: 1).fill()
    }
}
