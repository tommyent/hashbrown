import AppKit

/// A view hosted in the page for one block: a table, callout, diagram, image, formula, or rule.
protocol PageWidget: AnyObject {}

/// A widget whose text find searches too: table cells and callout bodies live outside the page's own text.
@MainActor
protocol FindableWidget: AnyObject {
    /// Finds `query` in reading order, with Find's Match Case and Whole Words, and keeps the matches for
    /// highlighting. Returns how many there are.
    func find(_ query: String, options: TextSearch.Options) -> Int
    /// Paints every match. `current` is the match on show, when it's in this widget.
    func highlightMatches(current: Int?)
    func clearMatches()
    /// Brings a match into view inside the widget (a wide table scrolls sideways) and returns its frame there.
    func reveal(_ match: Int) -> NSRect
}

extension FindableWidget {
    /// Case doesn't count, and parts of words do.
    func find(_ query: String) -> Int { find(query, options: TextSearch.Options()) }
}

@MainActor
final class WidgetFactory {
    weak var page: PageController?
    /// Whether the widgets built next accept edits.
    var editable = false
    /// Views from the current render, for VoiceOver.
    private(set) var liveViews: [NSView] = []

    /// Each widget lives in the text view once drawn, so a re-render must take the old ones out, including
    /// any an undo brought back.
    func retire(from textView: NSView) {
        textView.subviews.filter { $0 is PageWidget }.forEach { $0.removeFromSuperview() }
        liveViews.removeAll()
    }

    func table(_ block: MDBlock, theme: HBTheme, zoom: CGFloat, baseURL: URL? = nil) -> NSAttributedString {
        guard case .table(let id, let align, let header, let rows) = block else { return NSAttributedString() }
        let view = TableBlockView(blockID: id, align: align, header: header, rows: rows, theme: theme, zoom: zoom, editable: editable, baseURL: baseURL)
        view.onChange = { [weak self] align, header, rows in
            self?.page?.replaceTable(id: id, align: align, header: header, rows: rows)
        }
        view.definitions = { [weak self] in self?.page?.document.definitions ?? [:] }
        view.onType = { [weak self] align, header, rows, startsRun in
            self?.page?.typed(.table(id: id, align: align, header: header, rows: rows), name: "Edit Table", startsRun: startsRun)
        }
        view.onResize = { [weak self] in self?.page?.relayoutAttachments() }
        view.onCopyMarkdown = { [weak self] in self?.page?.copyMarkdown(block: id, section: false) }
        view.onCellFocus = { [weak self] in self?.page?.fieldFocused(inTable: true) }
        view.openLink = { [weak self] link in self?.page?.open(link) ?? false }
        return attachment(view: view, block: id.uuidString, widthHint: 420, measure: { width in
            view.layout(width: width)
            return view.fittingHeight
        }, drawWidth: { [weak self, weak view] column in
            view?.preferredWidth(column: column, limit: self?.page?.wideLimit ?? column) ?? column
        }, outset: { [weak view] in view?.leadingRail ?? 0 })
    }

    func mermaid(_ source: String, block: UUID, theme: HBTheme, zoom: CGFloat) -> NSAttributedString {
        let view = MermaidBlockView(blockID: block, source: source, theme: theme, zoom: zoom, editable: editable)
        view.onApply = { [weak self] updated in
            self?.page?.replaceCode(id: block, language: "mermaid", text: updated)
        }
        view.onType = { [weak self] text in self?.page?.typedSource(.code(id: block, language: "mermaid", text: text), name: "Edit Diagram") }
        view.onCancel = { [weak self] text in self?.page?.cancelSource(.code(id: block, language: "mermaid", text: text)) }
        view.canEdit = { [weak self] in self?.page?.allowEdit() ?? false }
        view.onResize = { [weak self] in self?.page?.relayoutAttachments() }
        view.onClose = { [weak self] in self?.page?.focus(after: block) }
        return attachment(view: view, block: block.uuidString, widthHint: 460, measure: { width in
            view.layout(width: width)
            return view.fittingHeight
        })
    }

    func image(alt: String, url: String, block: UUID, baseURL: URL?, theme: HBTheme, zoom: CGFloat) -> NSAttributedString {
        let view = ImageBlockView(alt: alt, url: url, baseURL: baseURL, theme: theme, zoom: zoom)
        view.chosenWidth = { [weak self] in self?.page?.imageWidth(block) }
        view.onSize = { [weak self] width in self?.page?.setImageWidth(width, of: block) }
        view.onResize = { [weak self] in self?.page?.relayoutAttachments() }
        return attachment(view: view, block: block.uuidString, widthHint: 360, measure: { width in
            view.layout(width: width)
            return view.fittingHeight
        })
    }

    func displayMath(_ latex: String, block: UUID, theme: HBTheme, zoom: CGFloat) -> NSAttributedString {
        let view = MathBlockView(latex: latex, theme: theme, zoom: zoom)
        if editable {
            view.toolTip = "Click to edit the formula"
            view.onEdit = { [weak self] in self?.page?.editFormula(id: block, latex: latex) }
        }
        return attachment(view: view, block: block.uuidString, widthHint: 240, measure: { width in
            view.layout(width: width)
            return view.fittingHeight
        })
    }

    func callout(id: UUID, kind: CalloutKind, title: String, blocks: [MDBlock], body: NSAttributedString, theme: HBTheme, zoom: CGFloat) -> NSAttributedString {
        let view = CalloutBlockView(kind: kind, title: title, body: body, theme: theme, zoom: zoom)
        view.onBodyFocus = { [weak self] in self?.page?.fieldFocused(inTable: false) }
        view.blockID = id
        view.openLink = { [weak self] link in self?.page?.open(link) ?? false }
        if editable {
            view.definitions = { [weak self] in self?.page?.document.definitions ?? [:] }
            view.edit(source: MarkdownSerializer.serialize(blocks)) { [weak self] kind, title, blocks in
                self?.page?.replace(.callout(id: id, kind: kind, title: title, blocks: blocks), name: "Edit Callout")
            }
            view.onType = { [weak self] kind, title, blocks, startsRun in
                self?.page?.typed(.callout(id: id, kind: kind, title: title, blocks: blocks), name: "Edit Callout", startsRun: startsRun)
            }
            // Typed text is in the document already; the page is drawn again to show it styled.
            view.onDone = { [weak self] in self?.page?.rebuild(keepUndo: true) }
        }
        return attachment(view: view, block: id.uuidString, widthHint: 460, measure: { width in
            view.layout(width: width)
            return view.fittingHeight
        })
    }

    func rule(block: UUID, theme: HBTheme) -> NSAttributedString {
        let view = RuleView(theme: theme)
        return attachment(view: view, block: block.uuidString, widthHint: 200, measure: { _ in 18 })
    }

    func html(_ source: String, block: UUID, baseURL: URL?, theme: HBTheme, zoom: CGFloat) -> NSAttributedString {
        let view = HTMLBlockView(blockID: block, source: source, baseURL: baseURL, theme: theme, zoom: zoom, editable: editable,
                                 onResize: { [weak self] in self?.page?.relayoutAttachments() },
                                 openLink: { [weak self] link in self?.page?.open(link) ?? false })
        view.onApply = { [weak self] updated in self?.page?.replaceHTML(id: block, source: updated) }
        view.onType = { [weak self] text in self?.page?.typedSource(.html(id: block, source: text), name: "Edit HTML") }
        view.onCancel = { [weak self] text in self?.page?.cancelSource(.html(id: block, source: text)) }
        view.canEdit = { [weak self] in self?.page?.allowEdit() ?? false }
        view.onClose = { [weak self] in self?.page?.focus(after: block) }
        return attachment(view: view, block: block.uuidString, widthHint: 460, measure: { width in
            view.layout(width: width)
            return view.fittingHeight
        })
    }

    private func attachment(view: NSView, block: String, widthHint: CGFloat, measure: @escaping (CGFloat) -> CGFloat,
                            drawWidth: @escaping (CGFloat) -> CGFloat = { $0 }, outset: @escaping () -> CGFloat = { 0 }) -> NSAttributedString {
        liveViews.append(view)
        let attachment = FlexAttachment(measure: measure)
        attachment.drawWidth = drawWidth
        attachment.outset = outset
        let cell = ViewCell(view: view)
        attachment.attachmentCell = cell
        cell.attachment = attachment
        view.frame.size = NSSize(width: widthHint, height: measure(widthHint))
        let string = NSMutableAttributedString(attachment: attachment)
        string.addAttributes([
            HBKey.block: block,
            HBKey.kind: "widget",
            .font: NSFont.systemFont(ofSize: 12)
        ], range: NSRange(location: 0, length: string.length))
        return string
    }
}

final class FlexAttachment: NSTextAttachment {
    var measure: (CGFloat) -> CGFloat
    /// How wide the widget is drawn for a given column width. A wide table breaks out of the prose column.
    var drawWidth: (CGFloat) -> CGFloat = { $0 }
    /// Room the widget keeps left of the text's margin for controls beside what it holds (a table's row buttons in
    /// Edit), so what it holds stays in place.
    var outset: () -> CGFloat = { 0 }
    init(measure: @escaping (CGFloat) -> CGFloat) {
        self.measure = measure
        super.init(data: nil, ofType: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    /// What the last layout gave the widget: its place in the text, and how wide it draws. Kept because asking
    /// again measures the widget again, and a table measures every cell.
    private(set) var placeSize = CGSize.zero
    private(set) var drawnWidth: CGFloat = 0
    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect, glyphPosition position: CGPoint, characterIndex charIndex: Int) -> CGRect {
        let width = max(80, lineFrag.width - position.x - (textContainer?.lineFragmentPadding ?? 0))
        drawnWidth = drawWidth(width)
        placeSize = CGSize(width: width, height: measure(drawnWidth))
        return CGRect(x: 0, y: -4, width: width, height: placeSize.height)
    }
}

final class ViewCell: NSTextAttachmentCell {
    let hosted: NSView
    init(view: NSView) {
        hosted = view
        super.init()
    }
    required init(coder: NSCoder) { fatalError() }
    override func cellSize() -> NSSize { hosted.frame.size }
    // TextKit asks the cell, not the attachment; without this every widget stays at its width hint.
    override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect, glyphPosition position: NSPoint, characterIndex charIndex: Int) -> NSRect {
        guard let attachment else { return super.cellFrame(for: textContainer, proposedLineFragment: lineFrag, glyphPosition: position, characterIndex: charIndex) }
        return attachment.attachmentBounds(for: textContainer, proposedLineFragment: lineFrag, glyphPosition: position, characterIndex: charIndex)
    }
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        guard let controlView else { return }
        if hosted.superview !== controlView { controlView.addSubview(hosted) }
        hosted.frame = hostedFrame(for: cellFrame, in: controlView)
    }

    /// The widget's frame for its place in the text: as wide as it asks, from the text's margin, moved left only as
    /// far as it must to stay inside the page (it was centered on the column, so it started left of the text).
    func hostedFrame(for cellFrame: NSRect, in view: NSView, width: CGFloat? = nil) -> NSRect {
        let width = width ?? (attachment as? FlexAttachment)?.drawWidth(cellFrame.width) ?? cellFrame.width
        var frame = cellFrame
        if width > cellFrame.width + 0.5 {
            frame = NSRect(x: max(16, min(cellFrame.minX, view.bounds.width - 16 - width)), y: cellFrame.minY, width: width, height: cellFrame.height)
        }
        let outset = (attachment as? FlexAttachment)?.outset() ?? 0
        guard outset > 0 else { return frame }
        return NSRect(x: frame.minX - outset, y: frame.minY, width: frame.width + outset, height: frame.height)
    }
    override func wantsToTrackMouse() -> Bool { false }
}

final class CalloutBlockView: NSView, PageWidget, FindableWidget, NSTextFieldDelegate {
    private let kind: CalloutKind
    private var onChange: ((CalloutKind, String, [MDBlock]) -> Void)?
    var blockID: UUID?

    /// The caret goes into the body, its text selected: a new callout left the caret on the line under it, and
    /// its "Write here." had to be clicked and selected before a word could be typed.
    func focusBody() {
        guard body.isEditable else { return }
        window?.makeFirstResponder(body)
        body.currentEditor()?.selectAll(nil)
    }

    /// While editing, the body is a field that shows its Markdown, as a table cell does, and a right-click
    /// changes the kind of callout. Return finishes; Option-Return starts a new line.
    func edit(source: String, onChange: @escaping (CalloutKind, String, [MDBlock]) -> Void) {
        self.onChange = onChange
        body.isHidden = false
        body.isEditable = true
        body.focusRingType = .default
        body.source = source
        body.placeholderString = "Write here"
        body.delegate = self
        toolTip = "Click the text to edit it. Right-click to change the kind of callout."
    }

    /// What's typed in the body, as it's typed, and whether this keystroke begins a run of typing; and
    /// the end of an edit whose text the document already has.
    var onType: ((CalloutKind, String, [MDBlock], Bool) -> Void)?
    /// The page's link reference definitions, which what's typed is read with.
    var definitions: () -> [String: String] = { [:] }
    var onDone: (() -> Void)?
    private var typing = false

    func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.insertNewline(_:)) || command == #selector(NSResponder.cancelOperation(_:)),
              let pageView = superview as? HBTextView, let blockID else { return false }
        if command == #selector(NSResponder.insertNewline(_:)),
           NSApp.currentEvent?.modifierFlags.intersection([.shift, .option]).isEmpty == false {
            textView.insertText("\n", replacementRange: textView.selectedRange())
            return true
        }
        guard window?.makeFirstResponder(pageView) == true else { return false }
        // Finishing the field can queue a rebuild. Locate the callout on the redrawn page.
        RunLoop.main.perform(inModes: [.default]) { [weak pageView] in
            MainActor.assumeIsolated {
                guard let pageView, pageView.window?.firstResponder === pageView, let page = pageView.page,
                      let range = page.shown.order.first(where: { $0.id == blockID.uuidString })?.range else { return }
                page.typeBelowBlock(endingAt: NSMaxRange(range))
            }
        }
        return true
    }

    /// The document takes what's typed, now: see `PageController.typed`.
    func controlTextDidChange(_ obj: Notification) {
        guard body.isEditable, onChange != nil else { return }
        body.validateEditing()
        let text = body.stringValue
        guard text != body.source else { return }
        body.source = text
        onType?(kind, title, MarkdownParser.parse(text, definitions: definitions()), !typing)
        typing = true
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        if typing, body.stringValue == body.source {
            typing = false
            // The page rebuilds this view, so the field finishes ending its edit first — and in `.default` mode
            // so a click elsewhere finishes its mouse-up tracking before the page relayouts underneath the pointer.
            RunLoop.main.perform(inModes: [.default]) { [onDone] in
                MainActor.assumeIsolated { onDone?() }
            }
            return
        }
        typing = false
        guard body.isEditable, let onChange, body.stringValue != body.source else {
            // Nothing changed: back to the styled text, a turn after the field has put its own plain text back.
            let styled = body.base
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                MainActor.assumeIsolated {
                    // Not under an edit that has begun since: overwriting an active edit would drop its text.
                    guard let self, self.onChange != nil, self.body.currentEditor() == nil else { return }
                    self.body.showLinks(styled)
                    self.body.isEditable = true
                }
            }
            return
        }
        let blocks = MarkdownParser.parse(body.stringValue, definitions: definitions())
        // The page rebuilds this view, so the field finishes ending its edit first.
        RunLoop.main.perform(inModes: [.default]) { [kind, title] in
            MainActor.assumeIsolated { onChange(kind, title, blocks) }
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let onChange, let source = body.source else { return nil }
        let blocks = MarkdownParser.parse(source, definitions: definitions())
        let menu = NSMenu()
        for other in CalloutKind.allCases {
            let item = ActionMenuItem(other.title) { [kind, title] in
                onChange(other, title == kind.title ? other.title : title, blocks)
            }
            item.state = other == kind ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    private let title: String
    private let theme: HBTheme
    private let zoom: CGFloat
    private let body = LinkField(labelWithString: "")
    var onBodyFocus: (() -> Void)? { didSet { body.onFocus = onBodyFocus } }
    var openLink: (Any) -> Bool = { _ in false } { didSet { body.openLink = openLink } }
    var fittingHeight: CGFloat = 64
    private var titleHeight: CGFloat = 18
    private var bodyHeight: CGFloat = 0
    override var isFlipped: Bool { true }

    init(kind: CalloutKind, title: String, body: NSAttributedString, theme: HBTheme, zoom: CGFloat) {
        self.kind = kind
        self.title = title
        self.theme = theme
        self.zoom = zoom
        super.init(frame: NSRect(x: 0, y: 0, width: 460, height: 64))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(title)
        self.body.cell = TableFieldCell(textCell: "")
        self.body.isBordered = false
        self.body.theme = theme
        self.body.font = Typography.font(Typography.body(zoom), theme: theme)
        self.body.textColor = theme.ink
        self.body.showLinks(body)
        self.body.isHidden = body.length == 0
        addSubview(self.body)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityChildren() -> [Any]? {
        body.linkElements.forEach { $0.setAccessibilityParent(self) }
        return (super.accessibilityChildren() ?? []) + body.linkElements
    }

    func layout(width: CGFloat) {
        frame.size.width = width
        let textWidth = max(40, width - 28)
        let titleFont = NSFont.systemFont(ofSize: 13 * zoom, weight: .semibold)
        titleHeight = ceil((title as NSString).boundingRect(
            with: NSSize(width: textWidth, height: 200),
            options: [.usesLineFragmentOrigin],
            attributes: [.font: titleFont]
        ).height)
        // An empty body still gets a line, for its "Write here".
        let line = ceil(Typography.font(Typography.body(zoom), theme: theme).boundingRectForFont.height)
        bodyHeight = body.isHidden ? 0 : max(line, ceil(body.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: 4000)).height ?? 0))
        body.frame = NSRect(x: 16, y: 12 + titleHeight + 6, width: textWidth, height: bodyHeight)
        fittingHeight = 12 + titleHeight + (body.isHidden ? 0 : 6 + bodyHeight) + 12
        frame.size.height = fittingHeight
        needsDisplay = true
    }

    private var matches: [NSRange] = []

    func find(_ query: String, options: TextSearch.Options) -> Int {
        matches = body.isHidden ? [] : TextSearch.ranges(of: query, in: body.base.string, options: options)
        return matches.count
    }

    func highlightMatches(current: Int?) {
        matches.isEmpty ? body.clearHighlight() : body.highlight(matches, current: current, theme: theme)
    }

    func clearMatches() {
        matches = []
        body.clearHighlight()
    }

    func reveal(_ match: Int) -> NSRect { body.frame }

    override func draw(_ dirtyRect: NSRect) {
        let accent = theme.calloutColor(kind)
        let card = bounds.insetBy(dx: 1, dy: 3)
        accent.withAlphaComponent(0.08).setFill()
        SafePath.rounded(card, radius: 6).fill()
        accent.setFill()
        let barHeight = max(4, card.height - 8)
        SafePath.rounded(NSRect(x: card.minX, y: card.minY + 4, width: 3, height: barHeight), radius: 1).fill()
        let titleRect = NSRect(x: 16, y: 12, width: bounds.width - 28, height: titleHeight)
        NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13 * zoom, weight: .semibold),
            .foregroundColor: accent
        ]).draw(with: titleRect, options: [.usesLineFragmentOrigin])
    }
}

/// Where a Markdown link goes. Web and mail links open in their apps; relative paths resolve beside the file.
/// `#anchors` stay with the page, which scrolls to the heading.
enum Links {
    /// A literal path keeps spaces and # characters inside a code span.
    struct FilePath {
        let path: String

        @MainActor init?(_ storage: NSAttributedString, at index: Int, in view: HBTextView? = nil) {
            guard storage.attribute(.link, at: index, effectiveRange: nil) == nil,
                  storage.attribute(HBKey.tag, at: index, effectiveRange: nil) == nil,
                  storage.attribute(HBKey.link, at: index, effectiveRange: nil) == nil else { return nil }
            let text = storage.string as NSString
            let line = text.lineRange(for: NSRange(location: index, length: 0))
            var range = NSRange()
            if storage.attribute(HBKey.code, at: index, longestEffectiveRange: &range, in: line) != nil {
                path = text.substring(with: range)
            } else {
                let before = text.rangeOfCharacter(from: .whitespacesAndNewlines, options: .backwards,
                                                   range: NSRange(location: line.location, length: index - line.location))
                let after = text.rangeOfCharacter(from: .whitespacesAndNewlines, range: NSRange(location: index, length: NSMaxRange(line) - index))
                let start = before.location == NSNotFound ? line.location : NSMaxRange(before)
                let end = after.location == NSNotFound ? NSMaxRange(line) : after.location
                let span = NSRange(location: start, length: end - start)
                let visible = view?.readText(in: span)
                let word = visible?.text ?? text.substring(with: span)
                var bare = word.drop(while: { "([{\"'“‘".contains($0) })
                while let last = bare.last, ")]}\"'”’.,;:!?".contains(last) { bare.removeLast() }
                let hit = NSRange(bare.startIndex..<bare.endIndex, in: word)
                let onPage = visible?.onPage(hit) ?? NSRange(location: start + hit.location, length: hit.length)
                guard !bare.isEmpty, NSLocationInRange(index, onPage) else { return nil }
                path = String(bare)
            }
        }

        func file(relativeTo base: URL?, repoRoot: URL? = nil) -> (url: URL, anchor: Anchor?)? {
            if let local = resolve(in: base) { return local }
            guard let base, let repoRoot, base != repoRoot, !path.hasPrefix("/"), !path.hasPrefix("~"),
                  !path.hasPrefix("./"), !path.split(separator: "/").contains("..") else { return nil }
            return resolve(in: repoRoot)
        }

        private func resolve(in base: URL?) -> (url: URL, anchor: Anchor?)? {
            if let url = existingFile(path, relativeTo: base) { return (url, nil) }
            guard let target = LinkCheck.lineTarget(path),
                  let url = existingFile(target.path, relativeTo: base) else { return nil }
            return (url, .line(target.line))
        }

        private func existingFile(_ literal: String, relativeTo base: URL?) -> URL? {
            let name = (literal as NSString).expandingTildeInPath
            guard !name.isEmpty, !name.contains("\0"), !name.contains("://"), name.hasPrefix("/") || base != nil else { return nil }
            let url = URL(fileURLWithPath: name, relativeTo: base).absoluteURL
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), !directory.boolValue else { return nil }
            return url
        }
    }

    static func resolve(_ link: Any, base: URL?) -> URL? {
        if let url = link as? URL { return url.scheme == nil ? resolve(url.relativeString, base: base) : url }
        guard var raw = (link as? String)?.trimmingCharacters(in: .whitespaces), !raw.isEmpty, !raw.hasPrefix("#") else { return nil }
        if let url = URL(string: raw), url.scheme != nil { return url }
        if raw.contains("@"), !raw.contains("/") { return URL(string: "mailto:" + raw) }
        // A file beside this one: its #section can't be opened in another app, so it's dropped.
        if let hash = raw.firstIndex(of: "#") { raw = String(raw[..<hash]) }
        let path = raw.removingPercentEncoding ?? raw
        return base.map { URL(fileURLWithPath: path, relativeTo: $0).standardizedFileURL }
    }
}

/// A text field whose links work like the page's. Read-only fields show styled text with live links; an
/// editable one shows its Markdown source while it's being edited.
/// A link inside a table cell or callout, for VoiceOver.
final class FieldLink: NSAccessibilityElement {
    private weak var field: LinkField?
    private let target: Any
    private let range: NSRange

    init(field: LinkField, target: Any, range: NSRange, label: String) {
        self.field = field
        self.target = target
        self.range = range
        super.init()
        setAccessibilityRole(.link)
        setAccessibilityLabel(label)
        setAccessibilityParent(field)
    }

    /// Whether the field still shows this link; it may have been given other text since.
    private var live: Bool {
        MainActor.assumeIsolated { field?.linkElements.contains { $0 === self } ?? false }
    }

    override func accessibilityFrame() -> NSRect {
        guard live else { return .zero }
        return MainActor.assumeIsolated { field?.screenRect(for: range) ?? .zero }
    }

    override func isAccessibilityEnabled() -> Bool { live }

    override func accessibilityPerformPress() -> Bool {
        guard live else { return false }
        return MainActor.assumeIsolated { field?.openLink(target) ?? false }
    }
}

final class LinkField: NSTextField {
    var openLink: (Any) -> Bool = { _ in false }
    var tableMenu: (() -> NSMenu?)?
    var onCommandReturn: (() -> Void)?
    var onTablePaste: (([[String]]) -> Void)?
    /// The cell's Markdown, shown while editing so links and formatting survive the edit.
    var source: String?
    /// The page's, for the font its Markdown is edited in.
    var theme: HBTheme?
    var onFocus: (() -> Void)?

    override func menu(for event: NSEvent) -> NSMenu? { tableMenu?() ?? super.menu(for: event) }

    /// Shows styled text. Link targets move to `HBKey.link`, so the theme's link color and underline stay.
    func showLinks(_ text: NSAttributedString) {
        isEditable = false
        isSelectable = true
        isBezeled = false
        drawsBackground = false
        usesSingleLineMode = false
        maximumNumberOfLines = 0
        cell?.wraps = true
        cell?.isScrollable = false
        lineBreakMode = .byWordWrapping
        let shown = NSMutableAttributedString(attributedString: text)
        shown.enumerateAttribute(.link, in: NSRange(location: 0, length: shown.length)) { value, range, _ in
            guard let value else { return }
            shown.removeAttribute(.link, range: range)
            shown.addAttribute(HBKey.link, value: value, range: range)
        }
        base = shown
        attributedStringValue = shown
        window?.invalidateCursorRects(for: self)
        // The field shows its links as styled text, so VoiceOver gets them as link elements it can press.
        linkElements = []
        shown.enumerateAttribute(HBKey.link, in: NSRange(location: 0, length: shown.length)) { value, range, _ in
            guard let value else { return }
            linkElements.append(FieldLink(field: self, target: value, range: range, label: shown.attributedSubstring(from: range).string))
        }
    }

    /// The field's links as elements VoiceOver can press. The table or callout holding the field lists them:
    /// a text field that lists children of its own loses its text to VoiceOver.
    private(set) var linkElements: [FieldLink] = []

    /// Where some of the shown text is on screen.
    func screenRect(for range: NSRange) -> NSRect {
        let (manager, container, storage) = layoutShown()
        // The layout manager holds its text weakly; the storage has to outlive the measuring.
        let rect = withExtendedLifetime(storage) {
            manager.boundingRect(forGlyphRange: manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)
        }
        return window?.convertToScreen(convert(rect, to: nil)) ?? .zero
    }

    /// The styled text as shown, without find highlights.
    private(set) var base = NSAttributedString()

    /// Paints find matches over the styled text. Left alone while the cell is being edited.
    func highlight(_ ranges: [NSRange], current: Int?, theme: HBTheme) {
        guard currentEditor() == nil else { return }
        let marked = NSMutableAttributedString(attributedString: base)
        for (index, range) in ranges.enumerated() where NSMaxRange(range) <= marked.length {
            marked.addAttribute(.backgroundColor, value: index == current ? theme.findCurrent : theme.findOther, range: range)
            if index == current { marked.addAttribute(.foregroundColor, value: theme.findInk, range: range) }
        }
        attributedStringValue = marked
    }

    func clearHighlight() {
        guard currentEditor() == nil, attributedStringValue != base else { return }
        attributedStringValue = base
    }

    /// Lays the shown text out the way the field draws it, to find what's under the pointer.
    private func layoutShown() -> (NSLayoutManager, NSTextContainer, NSTextStorage) {
        let storage = NSTextStorage(attributedString: attributedStringValue)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: bounds.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 2
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        return (manager, container, storage)
    }

    func link(at point: NSPoint, command: Bool) -> Any? {
        let (manager, container, storage) = layoutShown()
        guard storage.length > 0 else { return nil }
        let glyph = manager.glyphIndex(for: point, in: container)
        guard manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(point) else { return nil }
        let index = manager.characterIndexForGlyph(at: glyph)
        if let link = storage.attribute(HBKey.link, at: index, effectiveRange: nil) { return link }
        return command ? Links.FilePath(storage, at: index) : nil
    }

    override func mouseDown(with event: NSEvent) {
        if !isEditable, let link = link(at: convert(event.locationInWindow, from: nil), command: event.modifierFlags.contains(.command)),
           openLink(link) { return }
        super.mouseDown(with: event)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard !isEditable else { return }
        let (manager, container, storage) = layoutShown()
        storage.enumerateAttribute(HBKey.link, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value != nil else { return }
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            manager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
                self.addCursorRect(rect, cursor: .pointingHand)
            }
        }
    }

    /// A table cell takes focus in Read too, VoiceOver's or the keyboard's, to be read or copied: a field made as a
    /// label never does, selectable or not.
    var takesFocusWhileReading = false
    override var acceptsFirstResponder: Bool { (takesFocusWhileReading && isSelectable) || super.acceptsFirstResponder }

    override func becomeFirstResponder() -> Bool {
        if isEditable, let source {
            // Plain Markdown in the cell's own size.
            let size = attributedStringValue.length > 0
                ? (attributedStringValue.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize ?? 16 : 16
            attributedStringValue = NSAttributedString(string: source, attributes: [.font: Typography.font(size, theme: theme), .foregroundColor: textColor ?? .textColor])
            onFocus?()
        }
        return super.becomeFirstResponder()
    }
}

final class TableFieldEditor: NSTextView {
    weak var tableField: LinkField?
    var cachedIgnored: (text: String, ranges: [NSRange]) = ("", [])
    var hasSpellingMarks = false
    var lastCheckedCellText: String?
    var spellCheckRequestID = 0
    var spellReadyObserver: NotificationToken?
    var coldRecheckWork: DispatchWorkItem?
    var coldRecheckAttempts = 0
    var spellingCheckCalls = 0
    private static let tabularTypes = [NSPasteboard.PasteboardType("public.utf8-tab-separated-values-text"),
                                       NSPasteboard.PasteboardType("NSTabularTextPboardType")]

    override func handleTextCheckingResults(_ results: [NSTextCheckingResult], forRange range: NSRange, types checkingTypes: NSTextCheckingTypes, options: [NSSpellChecker.OptionKey: Any] = [:], orthography: NSOrthography, wordCount: Int) {
        if results.contains(where: { $0.resultType == .spelling }) {
            SpellService.shared.markReady()
            cancelRecentlyColdCellRecheck()
        } else if isContinuousSpellCheckingEnabled {
            if !SpellService.shared.isReady {
                observeSpellServiceReady()
                SpellService.shared.nudgeIfNotReady()
            } else if SpellService.shared.isRecentlyCold, range.length > 0 {
                scheduleRecentlyColdCellRecheck(delay: 0.5)
            }
        }
        let filtered = filterTableTextCheckingResults(results)
        super.handleTextCheckingResults(filtered, forRange: range, types: checkingTypes, options: options, orthography: orthography, wordCount: wordCount)
    }

    override func setSpellingState(_ value: Int, range charRange: NSRange) {
        if value != 0 {
            guard value == NSAttributedString.SpellingState.spelling.rawValue,
                  isContinuousSpellCheckingEnabled,
                  !SpellCheck.intersects(charRange, anyOf: ignoredMarkdownRanges()) else { return }
            hasSpellingMarks = true
        }
        super.setSpellingState(value, range: charRange)
    }

    override func checkSpelling(_ sender: Any?) {
        checkNextCellMisspelling()
    }

    override func showGuessPanel(_ sender: Any?) {
        guard isEditable else { return }
        checkNextCellMisspelling(preferSelection: true)
        NSSpellChecker.shared.spellingPanel.orderFront(sender)
    }

    override func changeSpelling(_ sender: Any?) {
        guard isEditable else { return }
        super.changeSpelling(sender)
    }

    override func ignoreSpelling(_ sender: Any?) {
        guard isEditable else { return }
        super.ignoreSpelling(sender)
    }

    override func toggleContinuousSpellChecking(_ sender: Any?) {
        guard isEditable else { return }
        AppState.shared.checkSpellingWhileTyping.toggle()
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if let action = item.action {
            if action == #selector(toggleAutomaticSpellingCorrection(_:))
                || action == #selector(toggleGrammarChecking(_:)) {
                (item as? NSMenuItem)?.state = .off
                return false
            }
            if action == #selector(toggleContinuousSpellChecking(_:)) {
                (item as? NSMenuItem)?.state = AppState.shared.checkSpellingWhileTyping ? .on : .off
                return isEditable
            }
            if action == #selector(showGuessPanel(_:))
                || action == #selector(checkSpelling(_:))
                || action == #selector(changeSpelling(_:))
                || action == #selector(ignoreSpelling(_:)) {
                return isEditable
            }
        }
        return super.validateUserInterfaceItem(item)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let menu = super.menu(for: event) else { return nil }
        guard !isContinuousSpellCheckingEnabled || isIgnoredForSpelling(atEvent: event) else { return menu }
        let copy = (menu.copy() as? NSMenu) ?? menu
        SpellMenu.stripSuggestions(from: copy)
        return copy
    }

    override func didChangeText() {
        super.didChangeText()
        lastCheckedCellText = nil
        if isContinuousSpellCheckingEnabled {
            if !SpellService.shared.isReady {
                observeSpellServiceReady()
                SpellService.shared.nudgeIfNotReady()
            } else if SpellService.shared.isRecentlyCold {
                scheduleRecentlyColdCellRecheck(delay: 0.7)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        checkCellSpellingIfNeeded()
    }

    override func paste(_ sender: Any?) {
        if pasteTable(from: .general) { return }
        super.paste(sender)
    }

    @discardableResult func pasteTable(from board: NSPasteboard) -> Bool {
        guard let paste = tableField?.onTablePaste else { return false }
        let tabular = board.availableType(from: Self.tabularTypes)
        guard let text = tabular.flatMap({ board.string(forType: $0) }) ?? board.string(forType: .string),
              let grid = TableBlockView.pastedRows(text, tabular: tabular != nil) else { return false }
        paste(grid)
        return true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36, event.modifierFlags.contains(.command),
           let insert = tableField?.onCommandReturn {
            insert()
            return
        }
        super.keyDown(with: event)
    }
}

final class TableActionButton: NSButton {
    var drawsButton = true { didSet { if drawsButton != oldValue { needsDisplay = true } } }
    override func draw(_ dirtyRect: NSRect) {
        if drawsButton { super.draw(dirtyRect) }
    }
    var onFocusChange: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?() }
        return accepted
    }
    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onFocusChange?() }
        return accepted
    }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, !isHidden else { return false }
        performClick(nil)
        return true
    }
}

private final class TableFieldCell: NSTextFieldCell {
    private lazy var tableEditor: TableFieldEditor = {
        let editor = TableFieldEditor()
        editor.isFieldEditor = true
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isGrammarCheckingEnabled = false
        return editor
    }()

    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        let field = controlView as? LinkField
        tableEditor.tableField = field
        tableEditor.setSpellChecking(field?.isEditable == true && AppState.shared.checkSpellingWhileTyping)
        return tableEditor
    }
}

final class TableBlockView: NSView, NSTextFieldDelegate, PageWidget, FindableWidget {
    let blockID: UUID
    var onChange: (([Align], [MDCell], [[MDCell]]) -> Void)?
    var onResize: (() -> Void)?
    var onCopyMarkdown: (() -> Void)?
    var openLink: (Any) -> Bool = { _ in false }
    /// A cell took the caret.
    var onCellFocus: (() -> Void)?
    private var header: [MDCell]
    private var rows: [[MDCell]]
    private var align: [Align]
    private let theme: HBTheme
    private let zoom: CGFloat
    private let editable: Bool
    /// The page's folder, where the pictures in its cells are.
    private let baseURL: URL?
    private var fields: [[LinkField]] = []
    private var rowButtons: [TableActionButton] = []
    private var columnButtons: [TableActionButton] = []
    private let appendRowButton = TableActionButton()
    private let appendColumnButton = TableActionButton()
    private var focusedColumn = 0
    /// 0 is the header.
    private var focusedRow = 0
    private var hoveredRow: Int?
    private var hoveredColumn: Int?
    let scroll = SidewaysScrollView()
    private let grid = TableGrid()
    /// Each column's width, as the last layout gave them.
    private(set) var columnWidths: [CGFloat] = []
    /// Room left of the table, in Edit, for the row buttons: the table is placed this far left of the text's margin.
    var leadingRail: CGFloat { editable ? 22 * zoom : 0 }
    /// At an edge with more of the table beyond it, a fade into the page says so (there was no hint it scrolled).
    private let leftFade = EdgeFade(), rightFade = EdgeFade()
    var fades: (left: Bool, right: Bool) { (!leftFade.isHidden, !rightFade.isHidden) }
    /// The header row's place while the page scrolls past the table, and what's drawn behind it there.
    private var headerShift: CGFloat = 0
    private let headerBand = HeaderBand()
    var fittingHeight: CGFloat = 44
    override var isFlipped: Bool { true }

    init(blockID: UUID, align: [Align], header: [MDCell], rows: [[MDCell]], theme: HBTheme, zoom: CGFloat, editable: Bool, baseURL: URL? = nil) {
        self.baseURL = baseURL
        self.blockID = blockID
        self.align = align
        self.header = header
        self.rows = rows
        self.theme = theme
        self.zoom = zoom
        self.editable = editable
        super.init(frame: NSRect(x: 0, y: 0, width: 420, height: 80))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        wantsLayer = true
        grid.theme = theme
        scroll.documentView = grid
        grid.onHover = { [weak self] point in self?.hover(at: point) }
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .none
        addSubview(scroll)
        for (fade, leading) in [(leftFade, true), (rightFade, false)] {
            fade.paper = theme.paper
            fade.leading = leading
            fade.isHidden = true
            addSubview(fade)
        }
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(updateFades), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        headerBand.theme = theme
        for (button, symbol, label, action) in [
            (appendRowButton, "plus", "Append table row", #selector(appendRow)),
            (appendColumnButton, "plus", "Append table column", #selector(appendColumn))
        ] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.isBordered = false
            button.contentTintColor = theme.accent
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.cell?.setAccessibilityLabel(label)
            button.target = self
            button.action = action
            button.isHidden = !editable
            grid.addSubview(button)
        }
        rebuildFields()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func accessibilityChildren() -> [Any]? {
        let links = fields.joined().flatMap(\.linkElements)
        links.forEach { $0.setAccessibilityParent(self) }
        return (super.accessibilityChildren() ?? []) + links
    }

    private func hover(at point: NSPoint?) {
        hoveredRow = point.flatMap { p in grid.rowEdges.firstIndex { p.y < $0 } }
        hoveredColumn = point.flatMap { p in grid.columnEdges.firstIndex { p.x < $0 } }
        updateActionVisibility()
    }

    private func updateActionVisibility() {
        let active = (window?.firstResponder as? TableFieldEditor)?.tableField
        let field = active?.isDescendant(of: self) == true ? active : nil
        let focusRow = field.map { $0.tag / 1000 }
        let focusColumn = field.map { $0.tag % 1000 }
        for (row, button) in rowButtons.enumerated() {
            button.drawsButton = row == hoveredRow || row == focusRow || window?.firstResponder === button
        }
        for (column, button) in columnButtons.enumerated() {
            button.drawsButton = column == hoveredColumn || column == focusColumn || window?.firstResponder === button
        }
    }

    /// What columnSizes last worked out. The page asks on every layout and every draw, and the answer only
    /// changes with what a cell shows, so whatever changes that sets this back to nil.
    private var sizes: (natural: [CGFloat], minimum: [CGFloat])?

    /// Each column as wide as its widest line, up to 360 points even for long tokens. A column of short values stays
    /// narrow: every column was at least 140 points, so an ID column took as much room as a column of sentences.
    private func columnSizes() -> (natural: [CGFloat], minimum: [CGFloat]) {
        if let sizes { return sizes }
        let columns = max(fields.first?.count ?? 1, 1)
        let padX = 12 * zoom
        let open = CGFloat.greatestFiniteMagnitude
        var natural = Array(repeating: 36 * zoom, count: columns)
        for line in fields {
            for (column, field) in line.enumerated() where column < columns {
                let oneLine = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: open, height: open)).width ?? 0
                natural[column] = max(natural[column], min(360 * zoom, ceil(oneLine) + padX * 2))
            }
        }
        let minimum = natural.map { HBMetrics.columnFloor(natural: $0, zoom: zoom) }
        sizes = (natural, minimum)
        return (natural, minimum)
    }

    /// A table that fits the prose column stays in it. A wider one breaks out, up to `limit`.
    func preferredWidth(column: CGFloat, limit: CGFloat) -> CGFloat {
        asked = (column, limit)
        let total = columnSizes().natural.reduce(0, +)
        return total <= column ? column : max(column, min(total, limit))
    }

    /// The room the page last offered, to tell whether a change inside the table changes how wide it draws.
    private var asked: (column: CGFloat, limit: CGFloat)?

    /// What's typed in a cell, as it's typed, and whether this keystroke begins a run of typing there.
    var onType: (([Align], [MDCell], [[MDCell]], Bool) -> Void)?
    /// The page's link reference definitions, which what's typed in a cell is read with.
    var definitions: () -> [String: String] = { [:] }
    /// The cell a run of typing is in.
    private var typingIn: Int?

    /// How many times the table has been laid out, and its grid drawn. The checks count them: a page left
    /// alone, with a cell being edited or not, does neither.
    private(set) var layouts = 0
    var gridDraws: Int { grid.draws }

    /// What a cell shows has changed: it's being edited as Markdown, or typed in, or is styled text again.
    /// The columns are measured again, and the page lays itself out again only if the table's own size came
    /// out different, which a cell's text mostly doesn't change.
    private func remeasure(keepColumns: Bool = false) {
        func outerWidth() -> CGFloat? { asked.map { preferredWidth(column: $0.column, limit: $0.limit) } }
        let before = (height: fittingHeight, width: outerWidth())
        if !keepColumns { sizes = nil }
        layout(width: offered)
        if fittingHeight != before.height || outerWidth() != before.width { onResize?() }
    }

    /// The room the page last gave the table, without the rail: what a change inside the table lays it out in again.
    /// Its own width holds the rail too, and laying out in that added another rail each time.
    private var offered: CGFloat = 420

    func layout(width: CGFloat) {
        layouts += 1
        offered = width
        let padX = 12 * zoom
        let padY = 7 * zoom
        let open = CGFloat.greatestFiniteMagnitude
        let (natural, minimum) = columnSizes()
        grid.controlTop = editable ? 22 * zoom : 0
        grid.showControls = editable
        // Only the columns' minimum widths, never a cell's longest word, require sideways scrolling. A table that
        // scrolls anyway may be up to twice its room, so a column of sentences isn't a word a line beside narrow ones.
        // shortcut: twice is a judgment, not measured against real reports; revisit if wide tables read badly.
        let tightest = zip(natural, minimum).map { min($0, $1) }.reduce(0, +)
        let room = tightest > width ? min(natural.reduce(0, +), max(tightest, width * 2)) : width
        let used = HBMetrics.columnWidths(natural: natural, minimum: minimum, available: room)
        columnWidths = used
        // In Edit the row buttons have a rail of their own left of the table, so the cells' text doesn't move.
        let rail = leadingRail
        grid.leftRail = rail
        frame.size.width = width + rail
        var x = rail
        let columnX = used.map { width -> CGFloat in
            let start = x
            x += width
            return start
        }
        var y = grid.controlTop
        var rowEdges: [CGFloat] = []
        for (row, line) in fields.enumerated() {
            let startY = y
            var textHeight = ceil(Typography.font(Typography.body(zoom), theme: theme).boundingRectForFont.height)
            for (column, field) in line.enumerated() where column < used.count {
                let font: [NSAttributedString.Key: Any] = [.font: field.font ?? Typography.font(Typography.body(zoom), theme: theme)]
                let longToken = field.stringValue.split(whereSeparator: \.isWhitespace)
                    .contains { (String($0) as NSString).size(withAttributes: font).width > used[column] - padX * 2 }
                field.cell?.lineBreakMode = longToken ? .byCharWrapping : .byWordWrapping
                let size = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: used[column] - padX * 2, height: open))
                textHeight = max(textHeight, ceil(size?.height ?? 0))
            }
            for (column, field) in line.enumerated() where column < used.count {
                field.frame = NSRect(x: columnX[column] + padX, y: y + padY, width: used[column] - padX * 2, height: textHeight)
            }
            y += textHeight + padY * 2
            rowButtons[row].frame = NSRect(x: 2 * zoom, y: startY + (y - startY - 18 * zoom) / 2, width: 18 * zoom, height: 18 * zoom)
            rowEdges.append(y)
        }
        let tableWidth = used.reduce(0, +)
        for (column, button) in columnButtons.enumerated() where used.indices.contains(column) {
            button.frame = NSRect(x: columnX[column] + used[column] / 2 - 9 * zoom, y: 2 * zoom, width: 18 * zoom, height: 18 * zoom)
        }
        appendRowButton.frame = NSRect(x: 2 * zoom, y: y + 2 * zoom, width: 18 * zoom, height: 18 * zoom)
        appendColumnButton.frame = NSRect(x: rail + tableWidth - 22 * zoom, y: 2 * zoom, width: 18 * zoom, height: 18 * zoom)
        let overflow = tableWidth > width + 0.5
        let bar = overflow && scroll.scrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        // The grid is drawn again only when its lines have moved. The page lays its widgets out far more
        // often than a table changes, and each time used to draw the grid again, under whatever cell was
        // being edited.
        let columnEdges = Array(columnX.dropFirst())
        let gridFrame = NSRect(x: 0, y: 0, width: rail + tableWidth, height: max(y + (editable ? 22 * zoom : 0), 24 * zoom))
        if grid.rowEdges != rowEdges || grid.columnEdges != columnEdges || grid.frame != gridFrame {
            grid.rowEdges = rowEdges
            grid.columnEdges = columnEdges
            grid.frame = gridFrame
            grid.needsDisplay = true
        }
        fittingHeight = gridFrame.height + bar
        frame.size.height = fittingHeight
        scroll.frame = bounds
        let fade = 28 * zoom
        leftFade.frame = NSRect(x: 0, y: 0, width: fade, height: gridFrame.height)
        rightFade.frame = NSRect(x: bounds.width - fade, y: 0, width: fade, height: gridFrame.height)
        updateFades()
        headerBand.columnEdges = columnEdges.map { $0 - rail }
        // The rows moved, and the header with them is back at the top: it's pinned again from where the page's view of
        // the table is now. The old shift, kept, left it past the end of a table that reflowed shorter.
        headerShift = 0
        placeHeader()
        pinHeader(visibleTop: pageVisibleTop() ?? visibleTop)
    }

    @objc private func updateFades() {
        let shown = scroll.contentView.bounds
        leftFade.isHidden = shown.minX <= 1
        rightFade.isHidden = shown.maxX >= grid.frame.width - 1
    }

    /// While the page scrolls past a tall table, its header row moves down to the top of the part in view, over a band
    /// of the header's colour, and stops at the table's last row. `visibleTop` is in the table's own coordinates.
    func pinHeader(visibleTop: CGFloat) {
        self.visibleTop = visibleTop
        guard let headerBottom = grid.rowEdges.first, let last = grid.rowEdges.last else { return }
        let shift = min(max(0, visibleTop - grid.controlTop), max(0, last - headerBottom))
        guard shift != headerShift else { return }
        let moved = shift - headerShift
        headerShift = shift
        fields.first?.forEach { $0.frame.origin.y += moved }
        placeHeader()
    }

    /// Where the view of the table last began, in its own coordinates: the page's, or what `pinHeader` was told.
    private var visibleTop: CGFloat = 0

    /// The header row's band where `headerShift` puts it.
    private func placeHeader() {
        guard let headerBottom = grid.rowEdges.first else { return }
        headerBand.isHidden = headerShift == 0
        headerBand.frame = NSRect(x: grid.leftRail, y: grid.controlTop + headerShift, width: grid.frame.width - grid.leftRail, height: headerBottom - grid.controlTop)
    }

    /// The page this table is on, whose scrolling moves the header row.
    private weak var pageClip: NSClipView?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let pageClip { NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: pageClip) }
        pageClip = window == nil ? nil : enclosingScrollView?.contentView
        guard let pageClip else { return }
        pageClip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(pageScrolled), name: NSView.boundsDidChangeNotification, object: pageClip)
        pageScrolled()
    }

    @objc private func pageScrolled() {
        if let top = pageVisibleTop() { pinHeader(visibleTop: top) }
    }

    private func pageVisibleTop() -> CGFloat? {
        guard let pageClip, superview != nil else { return nil }
        return convert(NSPoint(x: 0, y: pageClip.bounds.minY), from: pageClip).y
    }

    override var frame: NSRect {
        didSet { if frame.origin != oldValue.origin { pageScrolled() } }
    }

    /// The column menu also opens on a right-click, which keyboard and VoiceOver users can reach.
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = grid.convert(event.locationInWindow, from: nil)
        focusedColumn = max(0, grid.columnEdges.firstIndex { point.x < $0 } ?? grid.columnEdges.count)
        focusedRow = max(0, grid.rowEdges.firstIndex { point.y < $0 } ?? grid.rowEdges.count - 1)
        return tableMenu()
    }

    private func rebuildFields() {
        grid.subviews.forEach { $0.removeFromSuperview() }
        grid.addSubview(appendRowButton)
        grid.addSubview(appendColumnButton)
        headerShift = 0
        // Counted again whenever rows or columns change: it said "2 rows" after a third was added.
        setAccessibilityLabel("Table, \(HistoryText.count(header.count, "column")), \(HistoryText.count(rows.count, "row"))")
        fields = []
        rowButtons = []
        columnButtons = []
        sizes = nil
        func add(_ value: MDCell, row: Int, column: Int, headerRow: Bool) -> LinkField {
            let field = LinkField(labelWithString: "")
            field.cell = TableFieldCell(textCell: "")
            field.theme = theme
            field.font = Typography.font(Typography.body(zoom), bold: headerRow, theme: theme)
            field.textColor = theme.ink
            field.alignment = alignment(column)
            field.showLinks(PageRenderer.cellText(value.inlines, header: headerRow, alignment: alignment(column), theme: theme, zoom: zoom, baseURL: baseURL))
            field.isEditable = editable
            field.takesFocusWhileReading = true
            field.focusRingType = editable ? .default : .none
            field.source = value.inlines.map { item in
                switch item {
                case .hardBreak, .softBreak: return "\n"
                case .html(let tag) where InlineTag(tag)?.name == "br": return "\n"
                default: return MarkdownSerializer.serializeInlines([item])
                }
            }.joined()
            field.openLink = { [weak self] link in self?.openLink(link) ?? false }
            field.onFocus = { [weak self] in
                guard let self else { return }
                self.onCellFocus?()
                self.focusedColumn = column
                self.focusedRow = row
                DispatchQueue.main.async { [weak self] in self?.updateActionVisibility() }
                // A cell being edited shows its Markdown, which is rarely as wide as its styled text.
                self.remeasure(keepColumns: true)
            }
            field.tableMenu = { [weak self] in
                guard let self else { return nil }
                self.focusedRow = row
                self.focusedColumn = column
                return self.tableMenu()
            }
            field.onCommandReturn = { [weak self, weak field] in
                guard let self, let field else { return }
                self.insertRowBelow(field)
            }
            field.onTablePaste = { [weak self, weak field] grid in
                guard let self, let field else { return }
                self.paste(grid, into: field)
            }
            if !headerRow, header.indices.contains(column) { field.setAccessibilityLabel(header[column].plain) }
            field.delegate = self
            field.tag = row * 1000 + column
            grid.addSubview(field)
            return field
        }
        fields.append(header.enumerated().map { add($1, row: 0, column: $0, headerRow: true) })
        for (rowIndex, row) in rows.enumerated() {
            fields.append(row.enumerated().map { add($1, row: rowIndex + 1, column: $0, headerRow: false) })
        }
        for row in fields.indices {
            let button = TableActionButton(image: NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "Row actions") ?? NSImage(), target: self, action: #selector(showRowMenu(_:)))
            button.tag = row
            button.isBordered = false
            button.isHidden = !editable
            button.contentTintColor = theme.accent
            // On the cell too: it's what's read out, and without it every row's was the picture's "Row actions".
            button.setAccessibilityLabel(row == 0 ? "Header row actions" : "Row \(row) actions")
            button.cell?.setAccessibilityLabel(row == 0 ? "Header row actions" : "Row \(row) actions")
            button.toolTip = row == 0 ? "Header row actions" : "Row \(row) actions"
            button.onFocusChange = { [weak self] in DispatchQueue.main.async { self?.updateActionVisibility() } }
            rowButtons.append(button)
            grid.addSubview(button)
        }
        for column in header.indices {
            let button = TableActionButton(image: NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Column actions") ?? NSImage(), target: self, action: #selector(showColumnMenu(_:)))
            button.tag = column
            button.isBordered = false
            button.isHidden = !editable
            button.contentTintColor = theme.accent
            button.setAccessibilityLabel("Column \(column + 1) actions")
            button.cell?.setAccessibilityLabel("Column \(column + 1) actions")
            button.toolTip = "Column \(column + 1) actions"
            button.onFocusChange = { [weak self] in DispatchQueue.main.async { self?.updateActionVisibility() } }
            columnButtons.append(button)
            grid.addSubview(button)
        }
        // The header row over everything, with its band just under it, so it covers the rows it's pinned over.
        fields.first?.forEach { grid.addSubview($0) }
        if let first = fields.first?.first { grid.addSubview(headerBand, positioned: .below, relativeTo: first) }
        updateActionVisibility()
    }

    private var matches: [(row: Int, column: Int, range: NSRange)] = []

    func find(_ query: String, options: TextSearch.Options) -> Int {
        matches = []
        for (row, line) in fields.enumerated() {
            for (column, field) in line.enumerated() {
                matches += TextSearch.ranges(of: query, in: field.base.string, options: options).map { (row, column, $0) }
            }
        }
        return matches.count
    }

    func highlightMatches(current: Int?) {
        for (row, line) in fields.enumerated() {
            for (column, field) in line.enumerated() {
                let here = matches.indices.filter { matches[$0].row == row && matches[$0].column == column }
                if here.isEmpty { field.clearHighlight(); continue }
                field.highlight(here.map { matches[$0].range }, current: here.firstIndex { $0 == current }, theme: theme)
            }
        }
    }

    func clearMatches() {
        matches = []
        fields.joined().forEach { $0.clearHighlight() }
    }

    /// The history's marks: the cells that differ from the version compared with, as [row, column] with the header as
    /// row 0, marked as the page marks words added. Part of what each cell shows, so Find's highlights keep them.
    func markChanged(_ cells: Set<[Int]>) {
        for (row, line) in fields.enumerated() {
            for (column, field) in line.enumerated() where cells.contains([row, column]) {
                let marked = NSMutableAttributedString(attributedString: field.base)
                marked.addAttributes([ReviewKey.added: true, .foregroundColor: theme.calloutColor(.tip),
                                      .backgroundColor: theme.calloutColor(.tip).withAlphaComponent(0.25)],
                                     range: NSRange(location: 0, length: marked.length))
                field.showLinks(marked)
            }
        }
    }

    func reveal(_ match: Int) -> NSRect {
        guard matches.indices.contains(match) else { return bounds }
        let field = fields[matches[match].row][matches[match].column]
        field.scrollToVisible(field.bounds)
        return convert(field.bounds, from: field)
    }

    private func alignment(_ column: Int) -> NSTextAlignment {
        switch align.indices.contains(column) ? align[column] : .left {
        case .left: .left
        case .center: .center
        case .right: .right
        }
    }

    private func cell(row: Int, column: Int) -> MDCell {
        let line = row == 0 ? header : rows[row - 1]
        return line.indices.contains(column) ? line[column] : MDCell(inlines: [])
    }

    /// The edit ends: a cell whose Markdown changed is parsed again, and every cell goes back to styled text.
    /// Clicking through a cell without typing isn't an edit.
    func controlTextDidEndEditing(_ obj: Notification) {
        // A read-only cell only ever shows its styled text; clicking one mustn't turn it into plain text.
        guard let field = obj.object as? LinkField, field.isEditable else { return }
        DispatchQueue.main.async { [weak self] in self?.updateActionVisibility() }
        typingIn = nil
        let row = field.tag / 1000
        let column = field.tag % 1000
        let text = field.stringValue
        var changed = false
        if text != field.source {
            var parsed = cell(row: row, column: column)
            parsed.inlines = InlineParser.parse(text, definitions: definitions())
            if row == 0 { header[column] = parsed } else { rows[row - 1][column] = parsed }
            field.source = text
            changed = true
        }
        if changed { onChange?(align, header, rows) }
        // The field sets its own plain value once this returns, so the styled text goes back a turn later —
        // in `.default` mode so a click into a callout or paragraph below a wrapped table finishes its
        // mouse-up tracking before `remeasure()` shrinks the table and shifts views underneath the pointer.
        let styled = PageRenderer.cellText(cell(row: row, column: column).inlines, header: row == 0, alignment: alignment(column), theme: theme, zoom: zoom, baseURL: baseURL)
        RunLoop.main.perform(inModes: [.default]) { [weak self, weak field] in
            MainActor.assumeIsolated {
                // Not under an edit that has begun since: styled text there would be taken for what was typed,
                // and saved without its Markdown.
                guard let self, let field, field.currentEditor() == nil else { return }
                field.showLinks(styled)
                field.isEditable = self.editable
                self.remeasure()
            }
        }
    }

    /// Typing in a cell. A line too long for its column wraps, and the row grows to hold it: the text used
    /// to wrap under the cell's lower edge, out of sight, as if it hadn't wrapped at all.
    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? LinkField, field.isEditable else { return }
        // The field takes what's typed so far as its own text, which is what's measured.
        field.validateEditing()
        // And the document takes it, now: see `PageController.typed`.
        let text = field.stringValue
        if text != field.source {
            let row = field.tag / 1000
            let column = field.tag % 1000
            var parsed = cell(row: row, column: column)
            parsed.inlines = InlineParser.parse(text, definitions: definitions())
            if row == 0 { header[column] = parsed } else { rows[row - 1][column] = parsed }
            field.source = text
            onType?(align, header, rows, typingIn != field.tag)
            typingIn = field.tag
        }
        // The columns keep still while a cell is typed in, but the cell's own grows for a word wider than it, up
        // to what it gets when the cell is left: "Audit" under a one-letter heading broke across two lines.
        let column = field.tag % 1000
        if var kept = sizes, column < kept.natural.count {
            let open = CGFloat.greatestFiniteMagnitude
            let oneLine = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: open, height: open)).width ?? 0
            let wanted = min(360 * zoom, ceil(oneLine) + 12 * zoom * 2)
            if wanted > kept.natural[column] {
                kept.natural[column] = wanted
                kept.minimum[column] = HBMetrics.columnFloor(natural: wanted, zoom: zoom)
                sizes = kept
            }
        }
        remeasure(keepColumns: true)
    }

    static func pastedRows(_ text: String, tabular: Bool) -> [[String]]? {
        guard text.contains("\t") || tabular else { return nil }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let grid = CSVTable.parse(normalized, delimiter: normalized.contains("\t") ? "\t" : ",").rows
        return grid.count > 1 || (grid.first?.count ?? 0) > 1 ? grid : nil
    }

    private func paste(_ grid: [[String]], into field: LinkField) {
        // A Read cell takes focus to be read and copied; nothing it's sent may change the table.
        guard editable else { return }
        let startRow = field.tag / 1000
        let startColumn = field.tag % 1000
        field.source = field.stringValue
        window?.makeFirstResponder(nil)
        let neededColumns = startColumn + (grid.map(\.count).max() ?? 0)
        while header.count < neededColumns {
            header.append(MDCell(inlines: []))
            align.append(.left)
            for index in rows.indices { rows[index].append(MDCell(inlines: [])) }
        }
        while rows.count < startRow + grid.count - 1 {
            rows.append(Array(repeating: MDCell(inlines: []), count: header.count))
        }
        for (rowOffset, line) in grid.enumerated() {
            for (columnOffset, value) in line.enumerated() {
                let inlines = InlineParser.parse(value, definitions: definitions())
                if startRow + rowOffset == 0 { header[startColumn + columnOffset].inlines = inlines }
                else { rows[startRow + rowOffset - 1][startColumn + columnOffset].inlines = inlines }
            }
        }
        typingIn = nil
        rebuildFields()
        layout(width: offered)
        onType?(align, header, rows, true)
        onResize?()
        focus(row: startRow, column: startColumn)
        // The cells it wrote, marked a moment: it writes over the rows below without asking.
        let wrote = grid.enumerated().flatMap { offset, line in
            line.indices.compactMap { column -> LinkField? in
                let (row, at) = (startRow + offset, startColumn + column)
                return fields.indices.contains(row) && fields[row].indices.contains(at) ? fields[row][at] : nil
            }
        }
        wrote.forEach { $0.highlight([NSRange(location: 0, length: $0.base.length)], current: nil, theme: theme) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { wrote.forEach { $0.clearHighlight() } }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard let field = control as? NSTextField else { return false }
        let row = field.tag / 1000
        let column = field.tag % 1000
        focusedColumn = column
        focusedRow = row
        if commandSelector == #selector(NSResponder.insertNewline(_:)) ||
           commandSelector == #selector(NSResponder.insertLineBreak(_:)) ||
           commandSelector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) {
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                insertRowBelow(field)
            } else if editable {
                textView.insertText("\n", replacementRange: textView.selectedRange())
            }
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            window?.makeFirstResponder(superview)
            return true
        }
        if commandSelector == #selector(NSResponder.insertTab(_:)) {
            // Tab out of the last cell starts a new row, as in a spreadsheet. In Read it goes on to the page.
            if editable, row == fields.count - 1, column == (fields.first?.count ?? 1) - 1 {
                window?.makeFirstResponder(nil)
                insertRow(at: rows.count)
                focus(row: fields.count - 1, column: 0)
                return true
            }
            focus(row: row, column: column + 1)
            return true
        }
        if commandSelector == #selector(NSResponder.insertBacktab(_:)) {
            if row == 0 && column == 0 { return true }
            focus(row: row, column: column - 1)
            return true
        }
        return false
    }

    private func focus(row: Int, column: Int) {
        var row = row
        var column = column
        let width = fields.first?.count ?? 1
        if column >= width { column = 0; row += 1 }
        if column < 0 { column = width - 1; row -= 1 }
        guard fields.indices.contains(row), fields[row].indices.contains(column) else {
            // Past either end of the table, focus goes back to the page, which ends and commits the edit.
            window?.makeFirstResponder(superview)
            return
        }
        window?.makeFirstResponder(fields[row][column])
    }

    private func insertRowBelow(_ field: NSTextField) {
        guard editable else { return }
        let row = field.tag / 1000
        let column = field.tag % 1000
        window?.makeFirstResponder(nil)
        insertRow(at: row)
        focus(row: row + 1, column: column)
    }

    @objc private func showRowMenu(_ sender: NSButton) {
        guard editable else { return }
        focusedRow = sender.tag
        tableMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    @objc private func showColumnMenu(_ sender: NSButton) {
        guard editable else { return }
        focusedColumn = sender.tag
        tableMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    @objc private func appendRow() { if editable { insertRow(at: rows.count) } }
    @objc private func appendColumn() { if editable { insert(at: header.count) } }

    /// Rows, columns and alignment, for the cell last clicked or typed in.
    private func tableMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ActionMenuItem("Copy Table as Markdown") { [weak self] in self?.onCopyMarkdown?() })
        guard editable else { return menu }
        menu.addItem(.separator())
        // Nothing goes above the header, and it can't be deleted: a Markdown table always has one.
        if focusedRow > 0 { menu.addItem(ActionMenuItem("Insert Row Above") { [weak self] in self?.insertRow(at: (self?.focusedRow ?? 1) - 1) }) }
        menu.addItem(ActionMenuItem("Insert Row Below") { [weak self] in self?.insertRow(at: self?.focusedRow ?? 0) })
        if focusedRow > 0 { menu.addItem(ActionMenuItem("Delete Row") { [weak self] in self?.deleteRow() }) }
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem("Insert Column Left") { [weak self] in self?.insert(at: self?.focusedColumn ?? 0) })
        menu.addItem(ActionMenuItem("Insert Column Right") { [weak self] in self?.insert(at: (self?.focusedColumn ?? 0) + 1) })
        if header.count > 1 { menu.addItem(ActionMenuItem("Delete Column") { [weak self] in self?.deleteColumn() }) }
        menu.addItem(.separator())
        let current = align.indices.contains(focusedColumn) ? align[focusedColumn] : .left
        for (title, value) in [("Align Left", Align.left), ("Align Center", .center), ("Align Right", .right)] {
            let item = ActionMenuItem(title) { [weak self] in self?.setAlignment(value) }
            item.state = value == current ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    /// The table changed shape: new cells, a new layout, and the page saves it.
    private func reshaped() {
        rebuildFields()
        layout(width: offered)
        onChange?(align, header, rows)
        onResize?()
    }

    /// Puts the caret in the first header cell, with its text selected: where a new table starts.
    func focusFirstCell() {
        fields.first?.first?.selectText(nil)
    }

    func insertRow(at index: Int) {
        rows.insert(Array(repeating: MDCell(inlines: []), count: header.count), at: min(max(0, index), rows.count))
        reshaped()
    }

    private func deleteRow() {
        guard rows.indices.contains(focusedRow - 1) else { return }
        rows.remove(at: focusedRow - 1)
        focusedRow = min(focusedRow, rows.count)
        reshaped()
    }

    private func insert(at index: Int) {
        let index = min(max(0, index), header.count)
        let empty = MDCell(inlines: [])
        header.insert(empty, at: index)
        rows = rows.map { var row = $0; row.insert(empty, at: min(index, row.count)); return row }
        align.insert(.left, at: min(index, align.count))
        reshaped()
    }

    private func deleteColumn() {
        guard header.count > 1 else { return }
        let index = min(focusedColumn, header.count - 1)
        header.remove(at: index)
        rows = rows.map { var row = $0; if row.indices.contains(index) { row.remove(at: index) }; return row }
        if align.indices.contains(index) { align.remove(at: index) }
        reshaped()
    }

    private func setAlignment(_ value: Align) {
        while align.count < header.count { align.append(.left) }
        guard align.indices.contains(focusedColumn) else { return }
        align[focusedColumn] = value
        reshaped()
    }
}

final class TableGrid: NSView {
    var theme: HBTheme = .dracula
    var controlTop: CGFloat = 22
    /// In Edit, the rail left of the rows for their buttons.
    var leftRail: CGFloat = 0
    var showControls = false
    var rowEdges: [CGFloat] = []
    var columnEdges: [CGFloat] = []
    var onHover: ((NSPoint?) -> Void)?
    private var hoverArea: NSTrackingArea?
    /// How many times it has been drawn (see `TableBlockView.gridDraws`).
    private(set) var draws = 0
    override var isFlipped: Bool { true }

    /// The cells in reading order, then the buttons there to press, each once. The row and column buttons are drawn
    /// only on hover or focus but can always be pressed; in Read they're hidden and aren't listed. (They were listed in
    /// Read, and twice in Edit: AppKit lists a button by its cell, which the check for one already there missed.)
    override func accessibilityChildren() -> [Any]? {
        let controls = subviews.compactMap { $0 as? NSControl }.filter { !$0.isHidden }
        return controls.compactMap { $0 as? LinkField }.sorted { $0.tag < $1.tag } + controls.filter { !($0 is LinkField) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        onHover?(convert(event.locationInWindow, from: nil))
        super.mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        onHover?(nil)
        super.mouseExited(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        draws += 1
        // The table's own rows only. In Edit, the strips above and below hold the column and row buttons, and drawn
        // with the header's shade and the column lines they looked like empty rows.
        let rows = NSRect(x: leftRail, y: controlTop, width: bounds.width - leftRail, height: (rowEdges.last ?? bounds.height) - controlTop)
        let path = SafePath.rounded(rows.insetBy(dx: 0.5, dy: 0.5), radius: 8)
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        if let headerBottom = rowEdges.first {
            theme.tableHeader.withAlphaComponent(0.7).setFill()
            NSRect(x: rows.minX, y: rows.minY, width: rows.width, height: headerBottom - rows.minY).fill()
        }
        theme.tableLine.setFill()
        for edge in rowEdges.dropLast() {
            NSRect(x: rows.minX, y: edge - 0.5, width: rows.width, height: 1).fill()
        }
        for edge in columnEdges {
            NSRect(x: edge - 0.5, y: rows.minY, width: 1, height: rows.height).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        theme.tableLine.setStroke()
        path.lineWidth = 1
        path.stroke()
    }
}

/// Takes sideways swipes for a wide table and hands vertical ones on, so the page still scrolls over it.
/// A block's source editor (a diagram's, an HTML block's). ⌘↩ applies: as a key equivalent it never reached
/// `doCommandBy` as a new line, so it did nothing.
final class SourceEditor: NSTextView {
    var onCommandReturn: (() -> Void)?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.modifierFlags.contains(.command), [36, 76].contains(event.keyCode), let onCommandReturn {
            onCommandReturn()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// A fade from clear into the page's colour at one edge of a wide table, where there's more of it that side. Clicks
/// go through it.
final class EdgeFade: NSView {
    var paper: NSColor = .white
    /// At the table's leading edge, fading in from it; else at the trailing edge.
    var leading = false
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        NSGradient(starting: paper.withAlphaComponent(leading ? 1 : 0), ending: paper.withAlphaComponent(leading ? 0 : 1))?.draw(in: bounds, angle: 0)
    }
}

/// Behind a table's header row while it stays in view over the rows: the header's colour on the page's, the column
/// lines, and a line under it, as the grid draws them at the top.
final class HeaderBand: NSView {
    var theme: HBTheme = .paper
    var columnEdges: [CGFloat] = [] { didSet { if columnEdges != oldValue { needsDisplay = true } } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        theme.paper.setFill()
        bounds.fill()
        theme.tableHeader.withAlphaComponent(0.7).setFill()
        bounds.fill()
        theme.tableLine.setFill()
        for edge in columnEdges { NSRect(x: edge - 0.5, y: 0, width: 1, height: bounds.height).fill() }
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
}

final class SidewaysScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        let fits = (documentView?.frame.width ?? 0) <= bounds.width
        if fits || abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

final class MermaidBlockView: NSView, NSTextViewDelegate, PageWidget, FindableWidget {
    let blockID: UUID
    var onApply: ((String) -> Void)?
    /// Each keystroke in the source, and Cancel with the source as it was (`PageController.typedSource`).
    var onType: ((String) -> Void)?
    var onCancel: ((String) -> Void)?
    var canEdit: () -> Bool = { false }
    var onResize: (() -> Void)?
    /// After Apply or Cancel: the page takes the keyboard back.
    var onClose: (() -> Void)?
    private var source: String
    private let theme: HBTheme
    private let zoom: CGFloat
    private let editable: Bool
    private let editor = SourceEditor()
    private let applyButton = NSButton()
    private let cancelButton = NSButton()
    private(set) var editing = false
    /// The search, and the label holding the match on show, if it's in this diagram.
    private var query = ""
    /// For each match, the index of its label in `MermaidArtist.labels`.
    private var matched: [Int] = []
    private(set) var current: Int?
    /// Room under the diagram for the source editor and its buttons while editing.
    static let editorArea: CGFloat = 140
    var fittingHeight: CGFloat = 180

    init(blockID: UUID, source: String, theme: HBTheme, zoom: CGFloat, editable: Bool) {
        self.blockID = blockID
        self.source = source
        self.theme = theme
        self.zoom = zoom
        self.editable = editable
        super.init(frame: NSRect(x: 0, y: 0, width: 460, height: 200))
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        toolTip = editable ? "Click to edit the diagram. ⌘↩ applies, Esc cancels." : nil
        if editable {
            setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "Edit Diagram") { [weak self] in
                MainActor.assumeIsolated { self?.openEditor() ?? false }
            }])
        }
        wantsLayer = true
        layer?.cornerRadius = 10
        editor.font = Typography.font(12 * zoom, code: true)
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.onCommandReturn = { [weak self] in self?.apply() }
        editor.drawsBackground = true
        editor.backgroundColor = theme.codeBackground
        editor.textColor = theme.ink
        editor.insertionPointColor = theme.accent
        editor.string = source
        editor.delegate = self
        editor.isHidden = true
        applyButton.title = "Apply ⌘↩"
        applyButton.bezelStyle = .rounded
        applyButton.target = self
        applyButton.action = #selector(apply)
        applyButton.isHidden = true
        cancelButton.title = "Cancel"
        cancelButton.bezelStyle = .rounded
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        cancelButton.isHidden = true
        addSubview(editor)
        addSubview(applyButton)
        addSubview(cancelButton)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The diagram drawn, as typed while its source is open (it was set once, from the source the block was made with).
    override func accessibilityLabel() -> String? { MermaidArtist.describe(MermaidDiagram.parse(drawn)) }

    func layout(width: CGFloat) {
        frame.size.width = width
        let diagram = MermaidDiagram.parse(drawn)
        let below = editing ? Self.editorArea : 0
        fittingHeight = MermaidArtist.height(diagram, width: width, scale: zoom) + below
        frame.size.height = fittingHeight
        // Bottom-up: the buttons, then the source, then the diagram above them.
        applyButton.frame = NSRect(x: width - 112, y: 10, width: 100, height: 24)
        cancelButton.frame = NSRect(x: width - 200, y: 10, width: 84, height: 24)
        editor.frame = NSRect(x: 12, y: 42, width: width - 24, height: editing ? below - 50 : 0)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        theme.diagramFill.setFill()
        SafePath.rounded(bounds.insetBy(dx: 1, dy: 1), radius: 10).fill()
        var area = bounds
        if editing { area.origin.y += Self.editorArea; area.size.height -= Self.editorArea }
        let pad = min(12, max(0, area.width / 2 - 2), max(0, area.height / 2 - 2))
        let diagramRect = area.insetBy(dx: pad, dy: pad)
        guard diagramRect.width > 8, diagramRect.height > 8 else { return }
        MermaidArtist.draw(MermaidDiagram.parse(drawn), in: diagramRect, theme: theme, scale: zoom) { [matched, current, theme] label in
            guard matched.contains(label) else { return nil }
            return label == current ? theme.findCurrent : theme.findOther
        }
    }

    // Search finds the words drawn in the diagram, as typed too: node, edge and message labels.
    func find(_ query: String, options: TextSearch.Options) -> Int {
        self.query = query
        matched = MermaidArtist.labels(MermaidDiagram.parse(drawn)).enumerated().flatMap { index, label in
            Array(repeating: index, count: TextSearch.ranges(of: query, in: label, options: options).count)
        }
        return matched.count
    }

    func highlightMatches(current: Int?) {
        self.current = current.flatMap { matched.indices.contains($0) ? matched[$0] : nil }
        needsDisplay = true
    }

    func clearMatches() {
        query = ""
        matched = []
        current = nil
        needsDisplay = true
    }

    func reveal(_ match: Int) -> NSRect { bounds }

    override func resetCursorRects() {
        if editable, !editing { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func mouseDown(with event: NSEvent) { openEditor() }

    /// Opens the source under the diagram. A click, the Edit Diagram command and VoiceOver all come here.
    @discardableResult
    func openEditor() -> Bool {
        guard editable, !editing, canEdit() else { return false }
        setEditing(true)
        window?.makeFirstResponder(editor)
        return true
    }

    /// Opens or closes the source editor. The page is told, because the block's height changes with it.
    private func setEditing(_ on: Bool) {
        editing = on
        editor.isHidden = !on
        applyButton.isHidden = !on
        cancelButton.isHidden = !on
        layout(width: bounds.width)
        window?.invalidateCursorRects(for: self)
        onResize?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancel(); return }
        if event.keyCode == 36, event.modifierFlags.contains(.command) { apply(); return }
        super.keyDown(with: event)
    }

    @objc private func apply() {
        source = editor.string
        setEditing(false)
        onApply?(source)
        onClose?()
    }

    @objc private func cancelClicked() { cancel() }

    private func cancel() {
        editor.string = source
        setEditing(false)
        onCancel?(source)
        onClose?()
    }

    /// What's drawn: what's being typed while the source is open, else the applied source. (It was the applied source
    /// only, so the diagram didn't follow the typing.)
    private var drawn: String { editing ? editor.string : source }

    func textDidChange(_ notification: Notification) {
        guard editing else { return }
        onType?(editor.string)
        needsDisplay = true
        onResize?()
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
}

/// Web image downloads, stopped as soon as one is known to be bigger than an image should be: by the size
/// the server announces, or by what has arrived.
final class ImageDownloads: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let byteLimit = 25_000_000
    static let shared = ImageDownloads()
    private lazy var session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    /// Each download's bytes so far and what to do with the image. Tasks with a completion handler never
    /// report progress to a delegate, so these are plain tasks and the delegate does all of it.
    private var loads: [Int: (data: Data, done: (NSImage?) -> Void)] = [:]
    private let lock = NSLock()

    func load(_ url: URL, done: @escaping (NSImage?) -> Void) -> URLSessionTask {
        let task = session.dataTask(with: url)
        lock.withLock { loads[task.taskIdentifier] = (Data(), done) }
        task.resume()
        return task
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // A failed request, or one announcing more than an image should hold, stops before its body.
        completionHandler((200..<300).contains(status) && response.expectedContentLength <= Int64(Self.byteLimit) ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let over = lock.withLock { () -> Bool in
            loads[dataTask.taskIdentifier]?.data.append(data)
            return (loads[dataTask.taskIdentifier]?.data.count ?? 0) > Self.byteLimit
        }
        if over { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let load = lock.withLock({ loads.removeValue(forKey: task.taskIdentifier) }) else { return }
        let image = error == nil && load.data.count <= Self.byteLimit ? NSImage(data: load.data) : nil
        DispatchQueue.main.async { load.done(image) }
    }
}

final class ImageBlockView: NSView, PageWidget {
    /// The width picked for this picture, in points before zoom; nil while its size is automatic.
    var chosenWidth: () -> Double? = { nil }
    /// A width for the page to keep, or nil for automatic: where a drag ended, or what was picked in the menu.
    var onSize: ((Double?) -> Void)?
    /// The picture takes another size on the page: it has loaded, or its corner is being dragged.
    var onResize: (() -> Void)?
    private var image: NSImage?
    /// Set once loading has given up, so the reader sees what was meant to be here.
    private var failed = false
    private let alt: String
    private let theme: HBTheme
    private let zoom: CGFloat
    var fittingHeight: CGFloat = 48

    init(alt: String, url: String, baseURL: URL?, theme: HBTheme, zoom: CGFloat) {
        self.alt = alt
        self.theme = theme
        self.zoom = zoom
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 48))
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(alt.isEmpty ? "Image" : alt)
        wantsLayer = true
        if url.hasPrefix("http://") || url.hasPrefix("https://"), let remote = URL(string: url) {
            self.remote = remote
            // The setting first: turning web images off redraws the page, and a picture fetched earlier goes too.
            if AppState.shared.remoteImages, let cached = Self.cache.object(forKey: remote as NSURL) {
                image = cached
            } else if AppState.shared.remoteImages {
                load(remote)
            } else {
                blocked = true
                toolTip = "Web images are off in Settings. Click to open \(remote.host ?? "it") in your browser."
            }
        } else {
            // Spaces and brackets in a link are percent-encoded; the file's own name isn't.
            let file = URL(fileURLWithPath: url.removingPercentEncoding ?? url, relativeTo: baseURL).standardizedFileURL
            image = NSImage(contentsOf: file)
            failed = image == nil
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Web images already fetched, so a re-render (zoom, theme) doesn't fetch them again.
    static let cache = NSCache<NSURL, NSImage>()
    private var remote: URL?
    private var task: URLSessionTask?
    /// A web image left unloaded because web images are off.
    private var blocked = false

    deinit { task?.cancel() }

    /// Fetches the image, keeping it only if it's a sane size (see ImageDownloads).
    private func load(_ remote: URL) {
        task = ImageDownloads.shared.load(remote) { [weak self] loaded in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let loaded { Self.cache.setObject(loaded, forKey: remote as NSURL) }
                self.image = loaded
                self.failed = loaded == nil
                self.needsDisplay = true
                self.onResize?()
            }
        }
    }

    // MARK: Sizing

    /// No narrower than this, so there's always a corner to drag it back by.
    private static let narrowest: CGFloat = 48
    /// The picture as drawn, from the view's bottom left corner.
    private(set) var picture = NSSize.zero
    private var drag: (start: NSPoint, size: NSSize)?
    /// The width the pointer asks for. It stays after the drag, until the page draws the picture again at that width.
    private var dragged: CGFloat?
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var hoverArea: NSTrackingArea?

    /// Its own size, or the column's width when that's narrower. Also as wide as a picture can be made.
    private func automaticWidth(in column: CGFloat) -> CGFloat { min(image?.size.width ?? 0, column) }

    /// The corner that resizes the picture. A picture that's as small as they get has none.
    var grip: NSRect? {
        guard automaticWidth(in: bounds.width) > Self.narrowest else { return nil }
        return NSRect(x: picture.width - 28, y: 0, width: 28, height: 28)
    }

    /// What the picture's menu offers, and VoiceOver's actions; a width of nil is automatic.
    private var sizes: [(title: String, width: CGFloat?)] {
        guard grip != nil else { return [] }
        let widest = automaticWidth(in: bounds.width)
        var sizes: [(title: String, width: CGFloat?)] = [(title: "Automatic Size", width: nil)]
        for part: CGFloat in [0.75, 0.5, 0.25] where widest * part >= Self.narrowest {
            sizes.append((title: "\(Int(part * 100))%", width: widest * part))
        }
        return sizes
    }

    /// The Image Size menu, which the page puts in its own menu on a right-click here.
    var sizeMenu: NSMenu? {
        let sizes = sizes
        guard !sizes.isEmpty else { return nil }
        let automatic = chosenWidth() == nil
        let menu = NSMenu(title: "Image Size")
        for size in sizes {
            let item = ActionMenuItem(size.title) { [weak self] in self?.keep(size.width) }
            let current = size.width.map { !automatic && abs($0 - picture.width) < 0.5 } ?? automatic
            item.state = current ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        sizes.map { size in
            NSAccessibilityCustomAction(name: "Image Size: \(size.title)") { [weak self] in
                self?.keep(size.width)
                return true
            }
        }
    }

    /// Let the click or menu finish before changing the attachment's size.
    private func keep(_ width: CGFloat?) {
        let points = width.map { Double($0 / zoom) }
        RunLoop.main.perform(inModes: [.default]) { [weak self, onSize] in
            MainActor.assumeIsolated {
                onSize?(points)
                guard let self, self.superview != nil else { return }
                self.dragged = nil
                self.layout(width: self.bounds.width)
                self.onResize?()
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    func containsPicture(_ point: NSPoint) -> Bool {
        NSRect(origin: .zero, size: picture).contains(point) || grip?.contains(point) == true
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        hovering = containsPicture(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) { hovering = false }

    override func resetCursorRects() {
        guard let grip else { return }
        if #available(macOS 15.0, *) {
            addCursorRect(grip, cursor: .frameResize(position: .bottomRight, directions: .all))
        } else {
            addCursorRect(grip, cursor: .resizeLeftRight)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return super.mouseDragged(with: event) }
        // How far the pointer went along the picture's diagonal, in the window's coordinates: this view's own move
        // as it's resized.
        let right = event.locationInWindow.x - drag.start.x
        let down = drag.start.y - event.locationInWindow.y
        let (width, height) = (drag.size.width, drag.size.height)
        dragged = width * (1 + (right * width + down * height) / (width * width + height * height))
        layout(width: bounds.width)
        onResize?()
    }

    override func mouseUp(with event: NSEvent) {
        guard drag != nil else { return super.mouseUp(with: event) }
        drag = nil
        needsDisplay = true
        guard dragged != nil else { return }
        // Dragged out as far as it goes, it's automatic again, so it widens with the column.
        keep(picture.width < automaticWidth(in: bounds.width) - 4 ? picture.width : nil)
    }

    override func mouseDown(with event: NSEvent) {
        if let grip, grip.contains(convert(event.locationInWindow, from: nil)), !event.modifierFlags.contains(.control) {
            drag = (start: event.locationInWindow, size: picture)
            return
        }
        guard blocked, let remote else { return super.mouseDown(with: event) }
        NSWorkspace.shared.open(remote)
    }

    private var missingNote: NSAttributedString {
        let text = blocked
            ? (alt.isEmpty ? "Web image, not loaded" : "Web image, not loaded: \(alt)")
            : (alt.isEmpty ? "Image not found" : "Image not found: \(alt)")
        return NSAttributedString(string: text, attributes: [
            .font: NSFontManager.shared.convert(NSFont.systemFont(ofSize: 14 * zoom), toHaveTrait: .italicFontMask),
            .foregroundColor: theme.muted
        ])
    }

    func layout(width: CGFloat) {
        frame.size.width = width
        if let image, image.size.width > 0 {
            let widest = automaticWidth(in: width)
            let wanted = dragged ?? chosenWidth().map { CGFloat($0) * zoom } ?? widest
            let drawn = min(widest, max(Self.narrowest, wanted))
            picture = NSSize(width: drawn, height: image.size.height * drawn / image.size.width)
            fittingHeight = max(28, picture.height)
        } else {
            fittingHeight = placeholder.height + 8
        }
        frame.size.height = fittingHeight
        needsDisplay = true
    }

    /// Where a picture that isn't there is drawn instead: a dashed box with a picture symbol and the note, as wide
    /// as they need. It was the note alone, in italics, like any other text (B8.4).
    var placeholder: NSRect {
        let note = missingNote.size()
        return NSRect(x: 0, y: 4, width: min(bounds.width, ceil(note.width) + 56 * zoom), height: max(40 * zoom, ceil(note.height) + 20 * zoom))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let image else {
            guard failed || blocked else { return }
            let box = placeholder
            let frame = SafePath.rounded(box.insetBy(dx: 0.5, dy: 0.5), radius: 6 * zoom)
            theme.codeBackground.setFill()
            frame.fill()
            frame.setLineDash([4 * zoom, 3 * zoom], count: 2, phase: 0)
            theme.rule.setStroke()
            frame.stroke()
            let config = NSImage.SymbolConfiguration(pointSize: 15 * zoom, weight: .regular).applying(NSImage.SymbolConfiguration(paletteColors: [theme.muted]))
            if let symbol = NSImage(systemSymbolName: blocked ? "globe" : "photo", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                symbol.draw(in: NSRect(x: box.minX + 14 * zoom, y: box.midY - symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height))
            }
            let note = missingNote
            note.draw(at: NSPoint(x: box.minX + 40 * zoom, y: box.midY - note.size().height / 2))
            return
        }
        image.draw(in: NSRect(origin: .zero, size: picture))
        guard hovering || drag != nil, let grip else { return }
        let button = grip.insetBy(dx: 5, dy: 5)
        let box = SafePath.rounded(button, radius: 5)
        theme.paper.setFill()
        box.fill()
        theme.rule.setStroke()
        box.stroke()
        let config = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold).applying(NSImage.SymbolConfiguration(paletteColors: [theme.ink]))
        if let symbol = NSImage(systemSymbolName: "arrow.up.left.and.arrow.down.right", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            symbol.draw(in: NSRect(x: button.midX - symbol.size.width / 2, y: button.midY - symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height))
        }
    }
}

extension PageController {
    /// Prefer the same address and caption. Fall back to position when the caption changes.
    /// Only digests go to disk, since a web address can contain a private token or inline data.
    private func imageKey(_ block: UUID) -> (key: String, caption: String)? {
        if let imageKeys { return imageKeys[block] }
        var seen: [String: Int] = [:]
        var keys: [UUID: (key: String, caption: String)] = [:]
        var positions: [String: UUID] = [:]
        var captions: [String: UUID] = [:]
        var captionsSeen: [String: Int] = [:]
        func visit(_ blocks: [MDBlock]) {
            for item in blocks {
                switch item {
                case .image(let id, let alt, let url):
                    let place = seen[url, default: 0] + 1
                    seen[url] = place
                    let label = "\(url.utf8.count):\(url)\(alt)"
                    let copy = captionsSeen[label, default: 0] + 1
                    captionsSeen[label] = copy
                    let key = PageMemory.digest("\(place) \(url)")
                    let caption = PageMemory.digest("\(copy) \(label)")
                    keys[id] = (key, caption)
                    positions[key] = id
                    captions[caption] = id
                case .quote(_, let inner): visit(inner)
                default: break
                }
            }
        }
        visit(document.blocks)
        for (key, caption) in pageOptions.imageCaptions ?? [:] {
            guard let id = captions[caption], let old = keys[id]?.key, old != key else { continue }
            if let displaced = positions[key] { keys[displaced]?.key = old }
            positions[old] = positions[key]
            positions[key] = id
            keys[id]?.key = key
        }
        imageKeys = keys
        return keys[block]
    }

    /// Build the lookup only for pages with a saved size.
    func imageWidth(_ block: UUID) -> Double? {
        let widths = pageOptions.imageWidths
        guard !widths.isEmpty else { return nil }
        return imageKey(block).flatMap { widths[$0.key] }
    }

    /// Keeps a picture's width with the page's other display choices; nil makes it automatic. The file isn't changed.
    func setImageWidth(_ width: Double?, of block: UUID) {
        guard let image = imageKey(block) else { return }
        updatePageOptions {
            $0.imageWidths[image.key] = width
            var captions = $0.imageCaptions ?? [:]
            captions[image.key] = width == nil ? nil : image.caption
            $0.imageCaptions = captions.isEmpty ? nil : captions
        }
    }
}

final class MathBlockView: NSView, PageWidget {
    /// Set while editing: a click opens the formula's LaTeX.
    var onEdit: (() -> Void)?
    private let image: NSImage

    override func mouseDown(with event: NSEvent) {
        guard let onEdit else { return super.mouseDown(with: event) }
        onEdit()
    }

    override func resetCursorRects() {
        if onEdit != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }

    var fittingHeight: CGFloat

    init(latex: String, theme: HBTheme, zoom: CGFloat) {
        image = MathRenderer.image(latex: latex, fontSize: Typography.body(zoom), color: theme.ink, display: true)
        fittingHeight = image.size.height + 8
        super.init(frame: NSRect(x: 0, y: 0, width: max(40, image.size.width), height: fittingHeight))
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Math")
        setAccessibilityValue(latex)
    }
    required init?(coder: NSCoder) { fatalError() }
    func layout(width: CGFloat) {
        frame.size.width = width
        frame.size.height = fittingHeight
    }
    override func draw(_ dirtyRect: NSRect) {
        image.draw(at: NSPoint(x: 0, y: 4), from: .zero, operation: .sourceOver, fraction: 1)
    }
}

final class RuleView: NSView, PageWidget {
    let theme: HBTheme
    init(theme: HBTheme) {
        self.theme = theme
        super.init(frame: NSRect(x: 0, y: 0, width: 200, height: 18))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        theme.rule.setStroke()
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 0, y: bounds.midY))
        path.line(to: NSPoint(x: bounds.width, y: bounds.midY))
        path.lineWidth = 1
        path.stroke()
    }
}
