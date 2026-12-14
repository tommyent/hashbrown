import AppKit
import SwiftUI

/// Holds a NotificationCenter observer token and removes it automatically on deinit.
final class NotificationToken {
    private let token: NSObjectProtocol

    init(_ token: NSObjectProtocol) {
        self.token = token
    }

    deinit {
        NotificationCenter.default.removeObserver(token)
    }
}

/// Bottom-trailing overlay hosting the optional floating word count pill and the statistics popover.
/// Keeps a stable anchor in the hierarchy so `⌥⌘I` can open the popover even while the pill is hidden.
struct WordCountOverlay: View {
    @ObservedObject var page: PageController
    @ObservedObject private var app = AppState.shared

    /// Hides the floating pill while `ReloadPill` is showing so the two bottom overlays never collide
    /// at narrow page widths or beside a split pane. The anchor stays in place so `⌥⌘I` still works.
    static func showsPill(wordCountEnabled: Bool, reloadNotice: Int?) -> Bool {
        wordCountEnabled && reloadNotice == nil
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.clear
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if Self.showsPill(wordCountEnabled: app.showWordCount, reloadNotice: page.reloadNotice) {
                WordCountPill(page: page) { page.toggleStats() }
            }
        }
        .popover(isPresented: $page.showStats, arrowEdge: .top) {
            WordCountPopover(page: page)
        }
        .padding(.trailing, 18)
        .padding(.bottom, 14)
    }
}

/// Floating capsule showing live word count and reading time, or the selection against the page.
/// Not private: the checks draw it.
struct WordCountPill: View {
    @ObservedObject var page: PageController
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(page.statsPillText)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(Color(nsColor: page.theme.ink))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(PillSurface(shape: Capsule()))
        .shadow(color: .black.opacity(page.theme.isDark ? 0.28 : 0.08), radius: 8, y: 2)
        .help(page.statsTooltip)
        .accessibilityLabel(page.statsAccessibilityLabel)
        .accessibilityHint("Opens document statistics")
        .contextMenu {
            Button("Document Statistics") { action() }
            Divider()
            Button("Hide Word Count") { AppState.shared.showWordCount = false }
        }
    }
}

/// Words, characters, characters without spaces and reading time for the page, and for the selection
/// when there is one. Not private: the checks draw it.
struct WordCountPopover: View {
    @ObservedObject var page: PageController
    @ObservedObject private var app = AppState.shared

    private var statsHeader: (String, String)? {
        page.selectionStats == nil ? nil : ("Selection", "Page")
    }

    private var statsRows: [WordCountStatRow] {
        let pageStats = page.stats
        if let selection = page.selectionStats {
            return [
                comparisonRow("Words", selection: selection.words.formatted(), page: pageStats.words.formatted()),
                comparisonRow("Characters", selection: selection.characters.formatted(), page: pageStats.characters.formatted()),
                comparisonRow("Without spaces", selection: selection.charactersWithoutSpaces.formatted(), page: pageStats.charactersWithoutSpaces.formatted()),
                comparisonRow("Reading time", selection: selection.readingTime, page: pageStats.readingTime)
            ]
        }
        return [
            pageRow("Words", value: pageStats.words.formatted()),
            pageRow("Characters", value: pageStats.characters.formatted()),
            pageRow("Without spaces", value: pageStats.charactersWithoutSpaces.formatted()),
            pageRow("Reading time", value: pageStats.readingTime)
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Document Statistics")
                .font(.system(size: 13, weight: .semibold))
            WordCountStatsRows(header: statsHeader, rows: statsRows)
            Divider()
            Toggle("Show word count on page", isOn: $app.showWordCount)
                .font(.system(size: 12))
            Text("⌥⌘I   Reading time at \(DocumentStats.wordsPerMinute) words/min")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .accessibilityLabel("Reading time estimated at \(DocumentStats.wordsPerMinute) words per minute")
        }
        .padding(14)
        .frame(width: page.selectionStats == nil ? 248 : 300)
        .tint(Color(nsColor: page.theme.accent))
    }

    private func pageRow(_ label: String, value: String) -> WordCountStatRow {
        WordCountStatRow(label: label, primary: value, secondary: nil, accessibilityText: "\(label): \(value)")
    }

    private func comparisonRow(_ label: String, selection: String, page: String) -> WordCountStatRow {
        WordCountStatRow(label: label, primary: selection, secondary: page, accessibilityText: "\(label): Selection \(selection), Page \(page)")
    }
}

struct WordCountStatRow: Equatable {
    let label: String
    let primary: String
    let secondary: String?
    let accessibilityText: String
}

/// One row of the statistics popover as a single `AXStaticText` element spanning the whole row.
final class WordCountStatRowView: NSView {
    let labelField: NSTextField
    let primaryField: NSTextField
    let secondaryField: NSTextField?
    private let axLabel: String

    init(row: WordCountStatRow) {
        self.axLabel = row.accessibilityText

        let label = Self.makeLabel(row.label, font: .systemFont(ofSize: 13), color: .secondaryLabelColor, alignment: .left)
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        self.labelField = label

        let primary = Self.makeLabel(row.primary, font: .monospacedDigitSystemFont(ofSize: 13, weight: .medium), color: .labelColor, alignment: .right)
        self.primaryField = primary

        if let secondaryText = row.secondary {
            self.secondaryField = Self.makeLabel(secondaryText, font: .monospacedDigitSystemFont(ofSize: 13, weight: .regular), color: .secondaryLabelColor, alignment: .right)
        } else {
            self.secondaryField = nil
        }

        super.init(frame: .zero)
        for view in [label, primary] + (secondaryField.map { [$0] } ?? []) {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        var constraints = [
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.topAnchor.constraint(equalTo: topAnchor),
            label.bottomAnchor.constraint(equalTo: bottomAnchor),
            primary.firstBaselineAnchor.constraint(equalTo: label.firstBaselineAnchor)
        ]
        if let secondary = secondaryField {
            constraints.append(secondary.firstBaselineAnchor.constraint(equalTo: label.firstBaselineAnchor))
        }
        NSLayoutConstraint.activate(constraints)
    }

    required init?(coder: NSCoder) { nil }

    static func makeLabel(_ text: String, font: NSFont, color: NSColor, alignment: NSTextAlignment) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = font
        field.textColor = color
        field.alignment = alignment
        field.lineBreakMode = .byClipping
        field.setContentCompressionResistancePriority(.required, for: .horizontal)
        field.setContentHuggingPriority(.required, for: .horizontal)
        field.setAccessibilityElement(false)
        field.cell?.setAccessibilityElement(false)
        return field
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityLabel() -> String? { axLabel }
    override func accessibilityChildren() -> [Any]? { [] }
}

/// AppKit statistics table inside `WordCountPopover`. Modifiers on SwiftUI's `GridRow` apply to every
/// cell (making VoiceOver read each Selection | Page row three times), whereas this view exposes one
/// `AXStaticText` element per row and lets `AppChecks` inspect its accessibility tree off screen.
final class WordCountStatsView: NSView {
    private var currentHeader: (String, String)?
    private var currentRows: [WordCountStatRow] = []
    private(set) var rowViews: [WordCountStatRowView] = []

    func apply(header: (String, String)?, rows: [WordCountStatRow]) {
        if currentHeader?.0 == header?.0, currentHeader?.1 == header?.1, currentRows == rows { return }
        currentHeader = header
        currentRows = rows

        subviews.forEach { $0.removeFromSuperview() }
        layoutGuides.forEach { removeLayoutGuide($0) }
        rowViews = []

        var verticalViews: [NSView] = []
        let primaryGuide = NSLayoutGuide()
        addLayoutGuide(primaryGuide)
        let secondaryGuide = NSLayoutGuide()
        if header != nil { addLayoutGuide(secondaryGuide) }

        var constraints: [NSLayoutConstraint] = []

        if let (firstTitle, secondTitle) = header {
            let headerRow = NSView()
            headerRow.translatesAutoresizingMaskIntoConstraints = false
            headerRow.setAccessibilityElement(false)
            let first = WordCountStatRowView.makeLabel(firstTitle, font: .systemFont(ofSize: 11, weight: .medium), color: .secondaryLabelColor, alignment: .right)
            first.translatesAutoresizingMaskIntoConstraints = false
            let second = WordCountStatRowView.makeLabel(secondTitle, font: .systemFont(ofSize: 11, weight: .medium), color: .secondaryLabelColor, alignment: .right)
            second.translatesAutoresizingMaskIntoConstraints = false

            headerRow.addSubview(first)
            headerRow.addSubview(second)
            addSubview(headerRow)
            verticalViews.append(headerRow)

            constraints += [
                first.topAnchor.constraint(equalTo: headerRow.topAnchor),
                first.bottomAnchor.constraint(equalTo: headerRow.bottomAnchor),
                second.firstBaselineAnchor.constraint(equalTo: first.firstBaselineAnchor),
                first.trailingAnchor.constraint(equalTo: primaryGuide.trailingAnchor),
                first.leadingAnchor.constraint(greaterThanOrEqualTo: primaryGuide.leadingAnchor),
                second.trailingAnchor.constraint(equalTo: secondaryGuide.trailingAnchor),
                second.leadingAnchor.constraint(greaterThanOrEqualTo: secondaryGuide.leadingAnchor)
            ]
        }

        for row in rows {
            let rowView = WordCountStatRowView(row: row)
            rowView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(rowView)
            rowViews.append(rowView)
            verticalViews.append(rowView)

            constraints += [
                rowView.primaryField.trailingAnchor.constraint(equalTo: primaryGuide.trailingAnchor),
                rowView.primaryField.leadingAnchor.constraint(greaterThanOrEqualTo: primaryGuide.leadingAnchor),
                rowView.labelField.trailingAnchor.constraint(lessThanOrEqualTo: primaryGuide.leadingAnchor, constant: -12)
            ]
            if let secondaryField = rowView.secondaryField, header != nil {
                constraints += [
                    secondaryField.trailingAnchor.constraint(equalTo: secondaryGuide.trailingAnchor),
                    secondaryField.leadingAnchor.constraint(greaterThanOrEqualTo: secondaryGuide.leadingAnchor)
                ]
            }
        }

        if header != nil {
            constraints += [
                secondaryGuide.trailingAnchor.constraint(equalTo: trailingAnchor),
                primaryGuide.trailingAnchor.constraint(equalTo: secondaryGuide.leadingAnchor, constant: -16)
            ]
            let tightPrimary = primaryGuide.widthAnchor.constraint(equalToConstant: 0)
            tightPrimary.priority = .defaultLow
            let tightSecondary = secondaryGuide.widthAnchor.constraint(equalToConstant: 0)
            tightSecondary.priority = .defaultLow
            constraints += [tightPrimary, tightSecondary]
        } else {
            constraints.append(primaryGuide.trailingAnchor.constraint(equalTo: trailingAnchor))
            let tightPrimary = primaryGuide.widthAnchor.constraint(equalToConstant: 0)
            tightPrimary.priority = .defaultLow
            constraints.append(tightPrimary)
        }

        for (index, view) in verticalViews.enumerated() {
            constraints += [
                view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.trailingAnchor.constraint(equalTo: trailingAnchor)
            ]
            if index == 0 {
                constraints.append(view.topAnchor.constraint(equalTo: topAnchor))
            } else {
                constraints.append(view.topAnchor.constraint(equalTo: verticalViews[index - 1].bottomAnchor, constant: 6))
            }
            if index == verticalViews.count - 1 {
                constraints.append(view.bottomAnchor.constraint(equalTo: bottomAnchor))
            }
        }

        NSLayoutConstraint.activate(constraints)
    }

    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityChildren() -> [Any]? { rowViews }
}

struct WordCountStatsRows: NSViewRepresentable {
    let header: (String, String)?
    let rows: [WordCountStatRow]

    func makeNSView(context: Context) -> WordCountStatsView {
        let view = WordCountStatsView()
        view.apply(header: header, rows: rows)
        return view
    }

    func updateNSView(_ view: WordCountStatsView, context: Context) {
        view.apply(header: header, rows: rows)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WordCountStatsView, context: Context) -> CGSize? {
        let width = proposal.width ?? nsView.fittingSize.width
        nsView.frame.size.width = width
        nsView.layoutSubtreeIfNeeded()
        return CGSize(width: width, height: nsView.fittingSize.height)
    }
}

extension PageController {
    /// Delay before recounting a changed selection, so a mouse drag or held Shift-arrow coalesces into one count.
    static var selectionStatsDelay: TimeInterval = 0.08

    final class WeakTextView {
        weak var view: NSTextView?
        init(_ view: NSTextView) { self.view = view }
    }

    enum SelectionSource {
        case page
        case source
        case widget(WeakTextView)
    }

    var statsVisible: Bool {
        AppState.shared.showWordCount || showStats
    }

    var statsPillText: String {
        pageStatsWork == nil ? stats.pillText(selection: selectionStats) : "Counting…"
    }

    var statsTooltip: String {
        statsAccessibilityLabel + ". Click for document statistics (⌥⌘I)."
    }

    var statsAccessibilityLabel: String {
        pageStatsWork == nil ? stats.summary(selection: selectionStats) : "Counting words"
    }

    func toggleStats() {
        showStats.toggle()
    }

    /// Marks the page count stale and recounts only while the pill or popover is shown.
    func markStatsDirty() {
        statsDirty = true
        if pageStatsWork != nil {
            statsVisibilityChanged()
        } else if statsVisible {
            refreshPageStatsNow()
        }
    }

    func statsVisibilityChanged() {
        if statsVisible {
            refreshStatsNow(allowBackground: !showStats)
        } else {
            cancelStatsWork()
        }
    }

    func refreshStatsNow(allowBackground: Bool = false) {
        cancelStatsWork()
        // Turning on the pill reaches every open page in the same event.
        if allowBackground, statsDirty, rawText.utf8.count >= 64 * 1024 {
            // Capture the page here so even a temporary strong reference stays on the main actor.
            let finish = { @MainActor [weak self] (result: (DocumentStats, BlockStatsCache)) in
                guard !Task.isCancelled, let self else { return }
                self.pageStatsWork = nil
                self.applyPageCount(result)
                self.refreshSelectionStatsNow()
            }
            pageStatsWork = Task.detached(priority: .userInitiated) { [kind, htmlSource, rawText, document, blockStatsCache] in
                guard !Task.isCancelled else { return }
                let result = Self.countPage(kind, htmlSource, rawText, document, blockStatsCache, cancellable: true)
                await finish(result)
            }
            return
        }
        if statsDirty { refreshPageStatsNow() }
        refreshSelectionStatsNow()
    }

    private func cancelStatsWork() {
        selectionStatsWork?.cancel()
        selectionStatsWork = nil
        guard let pageStatsWork else { return }
        pageStatsWork.cancel()
        self.pageStatsWork = nil
    }

    func clearSelectionStats() {
        selectionStatsWork?.cancel()
        selectionStatsWork = nil
        if selectionStats != nil { selectionStats = nil }
    }

    /// Recomputes whole-page statistics. Markdown pages cache counts per block so typing only recounts
    /// the blocks that changed.
    private func refreshPageStatsNow() {
        applyPageCount(Self.countPage(kind, htmlSource, rawText, document, blockStatsCache))
    }

    private func applyPageCount(_ result: (DocumentStats, BlockStatsCache)) {
        #if APP_CHECKS
        pageCountRuns += 1
        #endif
        statsDirty = false
        blockStatsCache = result.1
        if stats != result.0 { stats = result.0 }
    }

    private nonisolated static func countPage(_ kind: FileKind, _ htmlSource: Bool, _ rawText: String,
                                             _ document: MDDocument, _ blockStatsCache: BlockStatsCache,
                                             cancellable: Bool = false) -> (DocumentStats, BlockStatsCache) {
        switch kind {
        case .markdown:
            var nextCache: BlockStatsCache = [:]
            nextCache.reserveCapacity(document.blocks.count)
            var total = DocumentStats.zero
            for block in document.blocks {
                if cancellable && Task.isCancelled { break }
                let counted: DocumentStats
                if let cached = blockStatsCache[block.id], cached.block == block {
                    counted = cached.stats
                } else {
                    counted = DocumentStats.count(block: block)
                }
                nextCache[block.id] = (block, counted)
                total += counted
            }
            return (total, nextCache)
        case .html:
            return (htmlSource ? DocumentStats.count(text: rawText) : DocumentStats.count(html: rawText), [:])
        default:
            return (DocumentStats.count(text: rawText), [:])
        }
    }

    func selectionDidChangeForStats() {
        lastSourceSelection = nil
        guard !(kind == .html && !htmlSource), let textView, textView.selectedRange().length > 0 else {
            clearSelectionStats()
            return
        }
        guard statsVisible else { return }
        scheduleSelectionStats(from: .page)
    }

    func sourceSelectionDidChangeForStats(_ range: NSRange) {
        lastSourceSelection = range
        if range.length == 0 {
            if textView?.window?.firstResponder is SourceTextView || textView?.selectedRange().length == 0 {
                clearSelectionStats()
            }
            return
        }
        guard statsVisible else { return }
        scheduleSelectionStats(from: .source)
    }

    func widgetSelectionDidChangeForStats(from editor: NSTextView) {
        guard let textView, editor !== textView,
              editor.window != nil, editor.window === textView.window else { return }
        updateCanComment()
        guard editor.isDescendant(of: textView) else { return }
        guard editor.selectedRange().length > 0 else {
            clearSelectionStats()
            return
        }
        guard statsVisible else { return }
        scheduleSelectionStats(from: .widget(WeakTextView(editor)))
    }

    private func scheduleSelectionStats(from source: SelectionSource) {
        guard pageStatsWork == nil else { return }
        selectionStatsWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.statsVisible else { return }
                self.selectionStatsWork = nil
                self.countSelectionNow(from: source)
            }
        }
        selectionStatsWork = work
        if Self.selectionStatsDelay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.selectionStatsDelay, execute: work)
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    private func refreshSelectionStatsNow() {
        if let responder = textView?.window?.firstResponder as? NSTextView {
            if responder === textView {
                countSelectionNow(from: .page)
                return
            }
            if responder is SourceTextView, showSource {
                lastSourceSelection = responder.selectedRange()
                countSelectionNow(from: .source)
                return
            }
            if let textView, responder.isDescendant(of: textView) {
                countSelectionNow(from: .widget(WeakTextView(responder)))
                return
            }
        }
        if showSource, let range = lastSourceSelection, range.length > 0 {
            countSelectionNow(from: .source)
            return
        }
        countSelectionNow(from: .page)
    }

    private func countSelectionNow(from source: SelectionSource) {
        switch source {
        case .page:
            guard !(kind == .html && !htmlSource), let textView, let storage = textView.textStorage else {
                if selectionStats != nil { selectionStats = nil }
                return
            }
            let range = textView.selectedRange()
            guard range.length > 0 else {
                if selectionStats != nil { selectionStats = nil }
                return
            }
            #if APP_CHECKS
            selectionCountRuns += 1
            #endif
            let counted: DocumentStats
            if !statsDirty, !showHistory, range.location == 0, range.length == storage.length {
                counted = stats
            } else if kind == .markdown {
                counted = countSelection(in: storage, range: range)
            } else {
                let clamped = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
                counted = clamped.length > 0 ? DocumentStats.count(text: (storage.string as NSString).substring(with: clamped)) : .zero
            }
            if selectionStats != counted { selectionStats = counted }
        case .source:
            guard showSource, let range = lastSourceSelection, range.length > 0 else {
                if selectionStats != nil { selectionStats = nil }
                return
            }
            let text = sourceText as NSString
            let clamped = NSIntersectionRange(range, NSRange(location: 0, length: text.length))
            guard clamped.length > 0 else {
                if selectionStats != nil { selectionStats = nil }
                return
            }
            #if APP_CHECKS
            selectionCountRuns += 1
            #endif
            let counted = DocumentStats.count(markdown: text.substring(with: clamped))
            if selectionStats != counted { selectionStats = counted }
        case .widget(let box):
            guard let editor = box.view, let textView,
                  editor.window != nil, editor.window === textView.window,
                  editor.isDescendant(of: textView) else { return }
            let range = editor.selectedRange()
            guard range.length > 0 else {
                if selectionStats != nil { selectionStats = nil }
                return
            }
            let text = editor.string as NSString
            let clamped = NSIntersectionRange(range, NSRange(location: 0, length: text.length))
            guard clamped.length > 0 else {
                if selectionStats != nil { selectionStats = nil }
                return
            }
            #if APP_CHECKS
            selectionCountRuns += 1
            #endif
            let selected = text.substring(with: clamped)
            let counted = (editing && isFieldEditorInsideLinkField(editor))
                ? DocumentStats.count(markdown: selected)
                : DocumentStats.count(text: selected)
            if selectionStats != counted { selectionStats = counted }
        }
    }

    private func isFieldEditorInsideLinkField(_ editor: NSTextView) -> Bool {
        if editor is TableFieldEditor { return true }
        var view = editor.superview
        while let current = view {
            if current is LinkField { return true }
            view = current.superview
        }
        return false
    }

    /// Resolves a block in `document` (or `archive`), walking into nested quotes when `part` is set.
    private func block(id: String, part: [Int]?) -> MDBlock? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        var current = document.blocks.first(where: { $0.id == uuid }) ?? archive[id]
        guard let part, !part.isEmpty else { return current }
        for index in part {
            guard case .quote(_, let children)? = current, children.indices.contains(index) else { return nil }
            current = children[index]
        }
        return current
    }

    /// Counts words and characters in a Markdown page selection from `storage`.
    /// Omits hidden inline HTML tag characters (`HBKey.tag`), characters the page adds for tags
    /// (`HBKey.shownForTag`), list markers (`HBKey.marker`), block separators (`HBKey.sep`), footnote labels
    /// (`HBKey.footnote`), and image filename placeholders; counts embedded widget views directly from `document`.
    func countSelection(in storage: NSTextStorage, range: NSRange) -> DocumentStats {
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
        guard clamped.length > 0 else { return .zero }
        let text = storage.string as NSString
        var segments: [DocumentStats.Segment] = []
        var at = clamped.location
        let end = NSMaxRange(clamped)

        // Reuse complete blocks in long drags. History can add deleted text to the rendered page.
        var blocks = clamped.length >= 8192 && !statsDirty && !showHistory ? shown.order[...] : []
        var cached = DocumentStats.zero
        while at < end {
            while let first = blocks.first, first.range.location < at { blocks.removeFirst() }
            if let first = blocks.first, first.range.location == at, first.range.length > 0, NSMaxRange(first.range) <= end,
               let id = UUID(uuidString: first.id), let count = blockStatsCache[id] {
                cached += count.stats
                segments.append(.boundary)
                at = NSMaxRange(first.range)
                continue
            }
            var run = NSRange()
            let attrs = storage.attributes(at: at, effectiveRange: &run)
            let pieceEnd = min(NSMaxRange(run), end)
            let piece = NSRange(location: at, length: pieceEnd - at)

            if (attrs[HBKey.sep] as? Bool) == true || attrs[HBKey.marker] != nil
                || attrs[HBKey.shownForTag] != nil || attrs[HBKey.footnote] != nil || attrs[HBKey.definition] != nil {
                segments.append(.boundary)
                at = pieceEnd
                continue
            }

            if let mark = attrs[HBKey.tag] as? InlineTagMark {
                // Expand to the full tag run (even if the selection starts or ends mid-tag or partial
                // styling split the tag across attribute runs) before testing whether it is still a valid tag.
                var tagStart = at
                while tagStart > 0 {
                    var before = NSRange()
                    if (storage.attribute(HBKey.tag, at: tagStart - 1, effectiveRange: &before) as? InlineTagMark) === mark {
                        tagStart = before.location
                    } else {
                        break
                    }
                }
                var tagEnd = pieceEnd
                while tagEnd < storage.length {
                    var after = NSRange()
                    if (storage.attribute(HBKey.tag, at: tagEnd, effectiveRange: &after) as? InlineTagMark) === mark {
                        tagEnd = NSMaxRange(after)
                    } else {
                        break
                    }
                }
                let fullTag = text.substring(with: NSRange(location: tagStart, length: tagEnd - tagStart))
                if mark.isTag(fullTag) {
                    if let parsed = InlineTag(fullTag), parsed.name == "br" || parsed.name == "img" {
                        segments.append(.boundary)
                    }
                    at = min(tagEnd, end)
                } else {
                    segments.append(.text(text.substring(with: piece)))
                    at = pieceEnd
                }
                continue
            }

            if let image = attrs[HBKey.image] as? InlineImage, image.placeholder != nil {
                segments.append(.boundary)
                at = pieceEnd
                continue
            }

            if let latex = attrs[HBKey.math] as? String {
                for _ in 0..<piece.length { segments.append(.text(latex)) }
                at = pieceEnd
                continue
            }

            if (attrs[HBKey.kind] as? String) == "widget" {
                if let id = attrs[HBKey.block] as? String,
                   let found = block(id: id, part: attrs[HBKey.part] as? [Int]) {
                    segments.append(.boundary)
                    segments.append(.block(found))
                    segments.append(.boundary)
                } else {
                    segments.append(.boundary)
                }
                at += 1
                continue
            }

            segments.append(.text(text.substring(with: piece)))
            at = pieceEnd
        }

        return cached + DocumentStats.count(segments: segments)
    }
}
