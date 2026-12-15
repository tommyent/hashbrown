import AppKit
import SwiftUI

/// One anchored comment's marker ranges in `HBTextView`'s `NSTextStorage`.
struct CommentSpan: Equatable {
    let id: String
    let openRange: NSRange
    let closeRange: NSRange

    var textRange: NSRange {
        NSRange(location: NSMaxRange(openRange), length: max(0, closeRange.location - NSMaxRange(openRange)))
    }
}

/// A margin comment icon exposed to assistive tools and UI checks.
final class CommentIconElement: NSAccessibilityElement {
    private weak var textView: HBTextView?
    let commentID: String
    let words: String

    init(textView: HBTextView, commentID: String, words: String) {
        self.textView = textView
        self.commentID = commentID
        self.words = words
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityLabel(words.isEmpty ? "Comment" : "Comment on “\(words)”")
        setAccessibilityParent(textView)
        setAccessibilityEnabled(true)
    }

    func matches(_ other: CommentIconElement) -> Bool {
        commentID == other.commentID && words == other.words
    }

    private var live: Bool {
        MainActor.assumeIsolated {
            guard let textView, let page = textView.page else { return false }
            return textView.commentSpans.contains(where: { $0.id == commentID })
                && page.comment(id: commentID)?.hasEntries == true
        }
    }

    override func isAccessibilityEnabled() -> Bool { live }

    override func accessibilityFrame() -> NSRect {
        guard live else { return .zero }
        return MainActor.assumeIsolated {
            guard let textView, let window = textView.window,
                  let rect = textView.commentIconRect(for: commentID) else { return .zero }
            return window.convertToScreen(textView.convert(rect, to: nil))
        }
    }

    override func accessibilityPerformPress() -> Bool {
        guard live else { return false }
        return MainActor.assumeIsolated {
            guard let textView else { return false }
            return textView.openComment(id: commentID)
        }
    }
}

extension HBTextView {
    /// Recomputes anchored comment spans from `HBKey.tag` comment markers in `textStorage`.
    func refreshCommentSpans() {
        guard hasTags, let storage = textStorage, storage.length > 0, let page, page.kind == .markdown else {
            if !commentSpans.isEmpty { commentSpans = [] }
            if hoveredCommentID != nil { hoveredCommentID = nil }
            return
        }
        let idsWithEntries = Set(page.documentComments.filter(\.hasEntries).map(\.id))
        guard !idsWithEntries.isEmpty else {
            if !commentSpans.isEmpty { commentSpans = [] }
            if hoveredCommentID != nil { hoveredCommentID = nil }
            return
        }

        // Gather merged marker runs in document order.
        var markers: [(id: String, closing: Bool, range: NSRange)] = []
        var lastMark: InlineTagMark?
        storage.enumerateAttribute(HBKey.tag, in: NSRange(location: 0, length: storage.length)) { value, span, _ in
            guard let mark = value as? InlineTagMark, let marker = mark.commentMarker else {
                lastMark = nil
                return
            }
            if mark === lastMark, let last = markers.last, NSMaxRange(last.range) == span.location {
                markers[markers.count - 1].range.length += span.length
            } else {
                markers.append((marker.id, marker.closing, span))
            }
            lastMark = mark
        }

        var openByID: [String: (range: NSRange, order: Int)] = [:]
        var order = 0
        var paired: [(order: Int, span: CommentSpan)] = []
        var seen = Set<String>()
        for marker in markers where idsWithEntries.contains(marker.id) {
            if !marker.closing {
                if openByID[marker.id] == nil {
                    openByID[marker.id] = (marker.range, order)
                    order += 1
                }
            } else if let open = openByID.removeValue(forKey: marker.id), !seen.contains(marker.id) {
                let span = CommentSpan(id: marker.id, openRange: open.range, closeRange: marker.range)
                if span.textRange.length > 0 {
                    seen.insert(marker.id)
                    paired.append((open.order, span))
                }
            }
        }
        paired.sort { $0.order < $1.order }
        commentSpans = paired.map(\.span)
        if let hovered = hoveredCommentID, !commentSpans.contains(where: { $0.id == hovered }) {
            hoveredCommentID = nil
        }
    }

    /// Sets the hovered comment ID (from pointer tracking or checks) and redraws if it changed.
    func setHoveredComment(_ id: String?) {
        guard hoveredCommentID != id else { return }
        hoveredCommentID = id
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    /// Soft wash strength for comment `id`: stronger while pointing at its icon or while its popover is open.
    func commentWashAlpha(for id: String) -> CGFloat {
        guard let page, commentSpans.contains(where: { $0.id == id }) else { return 0 }
        let emphasized = hoveredCommentID == id || page.activeCommentID == id
        return page.theme.commentWash(emphasized: emphasized).alphaComponent
    }

    /// Line-by-line wash rects in view coordinates behind the commented words of `id`.
    func commentWashRects(for id: String) -> [NSRect] {
        guard let span = commentSpans.first(where: { $0.id == id }) else { return [] }
        return commentWashRects(for: span)
    }

    func commentWashRects(for span: CommentSpan) -> [NSRect] {
        guard let layoutManager, let textContainer, let storage = textStorage,
              span.textRange.length > 0, NSMaxRange(span.textRange) <= storage.length else { return [] }
        let glyphRange = visibleGlyphRange(for: span.textRange)
        guard glyphRange.length > 0 else { return [] }
        let origin = textContainerOrigin
        let fallbackFont = Typography.font(Typography.body(page?.zoom ?? 1), theme: page?.theme)
        var rects: [NSRect] = []
        var lineStart = glyphRange.location
        let glyphEnd = NSMaxRange(glyphRange)
        while lineStart < glyphEnd {
            var lineGlyphRange = NSRange()
            let usedRect = layoutManager.lineFragmentUsedRect(forGlyphAt: lineStart, effectiveRange: &lineGlyphRange)
            let overlap = NSIntersectionRange(glyphRange, lineGlyphRange)
            if overlap.length > 0 {
                let bounds = layoutManager.boundingRect(forGlyphRange: overlap, in: textContainer)
                let minX = max(bounds.minX, usedRect.minX)
                let maxX = min(bounds.maxX, usedRect.maxX)
                let charIdx = min(layoutManager.characterIndexForGlyph(at: overlap.location), storage.length - 1)
                let style = storage.attribute(.paragraphStyle, at: charIdx, effectiveRange: nil) as? NSParagraphStyle
                let font = (storage.attribute(.font, at: charIdx, effectiveRange: nil) as? NSFont) ?? fallbackFont
                let fontHeight = ceil(layoutManager.defaultLineHeight(for: font))
                let lineSpacing = style?.lineSpacing ?? 0
                let tightHeight = min(usedRect.height, max(fontHeight, usedRect.height - lineSpacing))
                if maxX - minX > 0.5, tightHeight > 0.5 {
                    let rect = NSRect(
                        x: origin.x + minX - 2,
                        y: origin.y + usedRect.minY,
                        width: (maxX - minX) + 4,
                        height: tightHeight + 1
                    )
                    rects.append(rect)
                }
            }
            lineStart = max(lineStart + 1, NSMaxRange(lineGlyphRange))
        }
        return rects
    }

    struct CommentIconLayout {
        let span: CommentSpan
        let rect: NSRect
        let entryCount: Int
    }

    /// Computes margin icon frames for every anchored comment, avoiding collisions when multiple comments begin
    /// on the same visual line.
    func commentIconLayouts() -> [CommentIconLayout] {
        guard let page, let textContainer, !commentSpans.isEmpty else { return [] }
        let zoom = page.zoom
        let iconHeight = (20 * zoom).rounded()
        let baseWidth = (20 * zoom).rounded()
        let columnRight = textContainerOrigin.x + textContainer.size.width
        let baseX = min(columnRight + 10 * zoom, max(columnRight + 2, bounds.width - baseWidth - 4)).rounded()

        var layouts: [CommentIconLayout] = []
        for span in commentSpans {
            guard let firstLine = commentWashRects(for: span).first else { continue }
            let count = page.comment(id: span.id)?.entries.count ?? 1
            let width = count > 1 ? (baseWidth + 10 * zoom).rounded() : baseWidth
            let y = (firstLine.midY - iconHeight / 2).rounded()
            var x = min(baseX, max(columnRight + 2, bounds.width - width - 4)).rounded()
            // Avoid overlapping another icon on the same visual line.
            for existing in layouts where abs(existing.rect.midY - (y + iconHeight / 2)) < iconHeight * 0.85 {
                x = max(x, existing.rect.maxX + 4)
            }
            if x + width > bounds.width - 2 {
                x = max(2, bounds.width - width - 2)
            }
            layouts.append(CommentIconLayout(span: span, rect: NSRect(x: x, y: y, width: width, height: iconHeight), entryCount: count))
        }
        return layouts
    }

    func commentIconRect(for id: String) -> NSRect? {
        commentIconLayouts().first(where: { $0.span.id == id })?.rect
    }

    /// Hit-tests margin comment icons at a point in view coordinates.
    func commentIconHit(at point: NSPoint) -> String? {
        for layout in commentIconLayouts() {
            if layout.rect.insetBy(dx: -2, dy: -2).contains(point) { return layout.span.id }
        }
        return nil
    }

    /// Hit-tests washed comment spans at a point in view coordinates, preferring the innermost span when nested.
    func commentSpanHit(at point: NSPoint) -> String? {
        for span in commentSpans.sorted(by: { $0.textRange.length < $1.textRange.length }) {
            if commentWashRects(for: span).contains(where: { $0.contains(point) }) {
                return span.id
            }
        }
        return nil
    }

    /// Draws the soft theme wash behind commented words and small comment icons in the right margin.
    func drawComments(in dirtyRect: NSRect, visible: NSRange) {
        guard let page, !commentSpans.isEmpty else { return }
        let theme = page.theme
        let zoom = page.zoom

        // 1. Soft wash behind commented words (AA-checked tint per theme).
        for span in commentSpans where NSIntersectionRange(span.textRange, visible).length > 0 {
            let rects = commentWashRects(for: span)
            guard !rects.isEmpty else { continue }
            let emphasized = hoveredCommentID == span.id || page.activeCommentID == span.id
            let wash = theme.commentWash(emphasized: emphasized)
            wash.setFill()
            let radius = 3 * zoom
            for rect in rects where rect.intersects(dirtyRect) {
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            }
            if emphasized {
                theme.accent.withAlphaComponent(theme.isDark ? 0.55 : 0.45).setFill()
                for rect in rects where rect.intersects(dirtyRect) {
                    let bar = NSRect(x: rect.minX + 2, y: rect.maxY - 1.5, width: max(0, rect.width - 4), height: 1.5)
                    NSBezierPath(roundedRect: bar, xRadius: 0.75, yRadius: 0.75).fill()
                }
            }
        }

        // 2. Small comment icons in the margin beside each comment's first line.
        for layout in commentIconLayouts() where layout.rect.insetBy(dx: -4, dy: -4).intersects(dirtyRect) {
            let emphasized = hoveredCommentID == layout.span.id || page.activeCommentID == layout.span.id
            if emphasized {
                theme.primary.withAlphaComponent(theme.isDark ? 0.24 : 0.14).setFill()
                NSBezierPath(roundedRect: layout.rect, xRadius: 5 * zoom, yRadius: 5 * zoom).fill()
            }
            let tint = theme.accent.withAlphaComponent(emphasized ? 1.0 : 0.78)
            let symbolName = emphasized ? "bubble.left.fill" : "bubble.left"
            let config = NSImage.SymbolConfiguration(pointSize: 12 * zoom, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [tint]))
            if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
                let symSize = symbol.size
                let padX: CGFloat = 3 * zoom
                let symRect = NSRect(
                    x: (layout.rect.minX + padX).rounded(),
                    y: (layout.rect.midY - symSize.height / 2).rounded(),
                    width: symSize.width,
                    height: symSize.height
                )
                symbol.draw(in: symRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                if layout.entryCount > 1 {
                    let badge = NSAttributedString(string: "\(layout.entryCount)", attributes: [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5 * zoom, weight: .semibold),
                        .foregroundColor: tint
                    ])
                    let badgeSize = badge.size()
                    let badgePoint = NSPoint(
                        x: symRect.maxX + 2 * zoom,
                        y: (layout.rect.midY - badgeSize.height / 2).rounded()
                    )
                    badge.draw(at: badgePoint)
                }
            }
        }
    }

    /// Accessibility elements for each margin comment icon.
    func commentIconAccessibilityElements() -> [CommentIconElement] {
        guard let page, !commentSpans.isEmpty else { return [] }
        return commentSpans.map { span in
            let live = readText(in: span.textRange).text.trimmingCharacters(in: .whitespacesAndNewlines)
            let words = live.isEmpty ? (page.comment(id: span.id)?.words ?? "") : live
            return CommentIconElement(textView: self, commentID: span.id, words: words)
        }
    }

    /// Opens the comment thread popover for `id`, anchored beside its margin icon (or washed words).
    @discardableResult
    func openComment(id: String) -> Bool {
        guard let page else { return false }
        page.refreshComments()
        guard let comment = page.comment(id: id), comment.hasEntries else { return false }
        page.closeCommentPopover()
        page.activeCommentID = id

        let anchorRect = commentIconRect(for: id)
            ?? commentWashRects(for: id).first
            ?? NSRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)

        let popover = NSPopover()
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: page.theme.isDark ? .darkAqua : .aqua)
        let delegate = CommentPopoverDelegate { [weak page, weak popover] in
            guard let page else { return }
            if page.activeCommentPopover === popover {
                if let event = NSApp.currentEvent, event.type == .leftMouseDown {
                    page.transientClosedComment = (id: id, eventNumber: event.eventNumber)
                }
                page.activeCommentPopover = nil
                page.activeCommentID = nil
            }
        }
        popover.delegate = delegate

        let controller = CommentThreadViewController(
            comment: comment,
            theme: page.theme,
            onReply: { [weak page] text, refresh in
                guard let page, page.replyToComment(id: id, text: text) else { return }
                if let updated = page.comment(id: id) {
                    refresh(updated)
                }
            },
            onResolve: { [weak page] in
                _ = page?.resolveComment(id: id)
            },
            onCancel: { [weak popover] in
                popover?.close()
            }
        )
        controller.popoverDelegateHolder = delegate
        popover.contentViewController = controller
        page.activeCommentPopover = popover
        popover.show(relativeTo: anchorRect, of: self, preferredEdge: .maxX)
        return true
    }
}

extension PageController {
    /// Whether the current selection can take a comment (selected words inside one paragraph, heading, or list item).
    var canCommentSelection: Bool {
        commentableSelectionRange() != nil
    }

    /// Returns the clean character range inside `HBTextView`'s `textStorage` eligible for a comment, or `nil`
    /// when commenting is disabled (empty selection, non-Markdown, lossy file, widget/source editor focused,
    /// code block, raw HTML, definition, crossing blocks, or crossing list items).
    func commentableSelectionRange() -> NSRange? {
        guard kind == .markdown, !lossy, let textView, let storage = textView.textStorage, storage.length > 0 else {
            return nil
        }
        // Disable when focus is in an embedded widget editor (table cell, callout, diagram/HTML source)
        // or the Markdown-beside-the-page source editor.
        if let responder = textView.window?.firstResponder as? NSTextView, responder !== textView {
            if responder is TableFieldEditor || responder is SourceEditor || responder is SourceTextView
                || responder.isDescendant(of: textView) {
                return nil
            }
        }

        let rawSel = NSIntersectionRange(textView.selectedRange(), NSRange(location: 0, length: storage.length))
        guard rawSel.length > 0 else { return nil }

        let ns = storage.string as NSString
        var start = rawSel.location
        var end = NSMaxRange(rawSel)

        // Trim leading list markers and leading/trailing whitespace (including newlines) so markers never wrap
        // edge whitespace and closing markers never start a line.
        func isTrimmableWhitespace(at index: Int) -> Bool {
            if storage.attribute(HBKey.tag, at: index, effectiveRange: nil) != nil { return false }
            if storage.attribute(.attachment, at: index, effectiveRange: nil) != nil { return false }
            guard let scalar = UnicodeScalar(ns.character(at: index)) else { return false }
            return CharacterSet.whitespacesAndNewlines.contains(scalar)
        }
        func trimEdges() {
            while start < end {
                if (storage.attribute(HBKey.marker, at: start, effectiveRange: nil) as? Int ?? 0) > 0
                    || (storage.attribute(HBKey.footnote, at: start, effectiveRange: nil) as? FootnoteMark)?.definition == true
                    || isTrimmableWhitespace(at: start) {
                    start += 1
                } else if let mark = storage.attribute(HBKey.tag, at: start, effectiveRange: nil) as? InlineTagMark,
                          mark.neverShow {
                    var run = NSRange()
                    _ = storage.attribute(HBKey.tag, at: start, effectiveRange: &run)
                    let after = NSMaxRange(run)
                    if after < end, isTrimmableWhitespace(at: after) {
                        start = after
                    } else {
                        break
                    }
                } else {
                    break
                }
            }
            while end > start {
                if isTrimmableWhitespace(at: end - 1) {
                    end -= 1
                } else if let mark = storage.attribute(HBKey.tag, at: end - 1, effectiveRange: nil) as? InlineTagMark,
                          mark.neverShow {
                    var run = NSRange()
                    _ = storage.attribute(HBKey.tag, at: end - 1, effectiveRange: &run)
                    if run.location > start, isTrimmableWhitespace(at: run.location - 1) {
                        end = run.location
                    } else {
                        break
                    }
                } else {
                    break
                }
            }
        }
        trimEdges()
        guard end > start else { return nil }

        // Keep boundaries outside atomic inline spans (`code`, `math`, `image`, `footnote`, `verbatim`, `shownForTag`)
        // and outside HTML tags / hidden comment markers so markers never split an inline construct.
        func snapOutsideAtomic() {
            let full = NSRange(location: 0, length: storage.length)
            let atomicKeys: [NSAttributedString.Key] = [
                HBKey.code, HBKey.math, HBKey.image, HBKey.footnote, HBKey.verbatim, HBKey.shownForTag
            ]
            for key in atomicKeys {
                if start > 0, start < storage.length,
                   let val = storage.attribute(key, at: start, effectiveRange: nil),
                   let prev = storage.attribute(key, at: start - 1, effectiveRange: nil),
                   sameAtomic(val, prev) {
                    var run = NSRange()
                    _ = storage.attribute(key, at: start, longestEffectiveRange: &run, in: full)
                    start = run.location
                }
                if end > 0, end < storage.length,
                   let val = storage.attribute(key, at: end - 1, effectiveRange: nil),
                   let next = storage.attribute(key, at: end, effectiveRange: nil),
                   sameAtomic(val, next) {
                    var run = NSRange()
                    _ = storage.attribute(key, at: end - 1, longestEffectiveRange: &run, in: full)
                    end = NSMaxRange(run)
                }
            }
            if start > 0, start < storage.length,
               let mark = storage.attribute(HBKey.tag, at: start, effectiveRange: nil) as? InlineTagMark,
               let prev = storage.attribute(HBKey.tag, at: start - 1, effectiveRange: nil) as? InlineTagMark,
               mark === prev {
                var run = NSRange()
                _ = storage.attribute(HBKey.tag, at: start, longestEffectiveRange: &run, in: full)
                start = mark.neverShow ? NSMaxRange(run) : run.location
            }
            if end > 0, end < storage.length,
               let mark = storage.attribute(HBKey.tag, at: end - 1, effectiveRange: nil) as? InlineTagMark,
               let next = storage.attribute(HBKey.tag, at: end, effectiveRange: nil) as? InlineTagMark,
               mark === next {
                var run = NSRange()
                _ = storage.attribute(HBKey.tag, at: end - 1, longestEffectiveRange: &run, in: full)
                end = mark.neverShow ? run.location : NSMaxRange(run)
            }
        }

        func sameAtomic(_ a: Any, _ b: Any) -> Bool {
            if let oa = a as? InlineImage, let ob = b as? InlineImage { return oa === ob }
            if let oa = a as? FootnoteMark, let ob = b as? FootnoteMark { return oa === ob }
            if let oa = a as? InlineTagMark, let ob = b as? InlineTagMark { return oa === ob }
            if let ba = a as? Bool, let bb = b as? Bool { return ba && bb }
            if let sa = a as? String, let sb = b as? String { return sa == sb }
            return true
        }

        snapOutsideAtomic()
        trimEdges()
        guard end > start else { return nil }
        let range = NSRange(location: start, length: end - start)

        // Verify the entire range stays inside one paragraph, heading, or single list item.
        let allowedKinds: Set<String> = ["paragraph", "heading", "list"]
        guard let blockID = storage.attribute(HBKey.block, at: range.location, effectiveRange: nil) as? String,
              let blockKind = storage.attribute(HBKey.kind, at: range.location, effectiveRange: nil) as? String,
              allowedKinds.contains(blockKind) else {
            return nil
        }
        let firstPart = storage.attribute(HBKey.part, at: range.location, effectiveRange: nil) as? [Int]

        var valid = true
        storage.enumerateAttributes(in: range) { attrs, sub, stop in
            if (attrs[HBKey.sep] as? Bool) == true
                || attrs[.attachment] != nil
                || attrs[HBKey.definition] != nil
                || (attrs[HBKey.block] as? String) != blockID
                || (attrs[HBKey.kind] as? String) != blockKind
                || (attrs[HBKey.part] as? [Int]) != firstPart {
                valid = false
                stop.pointee = true
                return
            }
            if blockKind == "list", (attrs[HBKey.marker] as? Int ?? 0) > 0 {
                valid = false
                stop.pointee = true
                return
            }
            if blockKind == "list" {
                // Reject a newline inside the selection that starts a new list item.
                var search = sub.location
                let limit = NSMaxRange(sub)
                while search < limit {
                    let nl = ns.range(of: "\n", options: [], range: NSRange(location: search, length: limit - search))
                    if nl.location == NSNotFound { break }
                    let after = nl.location + 1
                    if after < storage.length, (storage.attribute(HBKey.marker, at: after, effectiveRange: nil) as? Int ?? 0) > 0 {
                        valid = false
                        stop.pointee = true
                        return
                    }
                    search = after
                }
            }
        }
        guard valid else { return nil }

        let visible = textView.readText(in: range).text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !visible.isEmpty else { return nil }
        return range
    }

    /// Adds a comment anchored to the current selection in reading or Edit mode, leaving every other block's
    /// bytes untouched, marking the window edited, and registering one Undo step.
    @discardableResult
    func addComment(text: String, author: String = NSUserName(), date: Date = Date(),
                    timeZone: TimeZone = .current, id: String? = nil) -> String? {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty,
              let sel = commentableSelectionRange(),
              let textView, let storage = textView.textStorage else { return nil }
        guard let blockEntry = shown.order.first(where: { NSIntersectionRange($0.range, sel) == sel }),
              let blockUUID = UUID(uuidString: blockEntry.id),
              let blockIndex = document.blocks.firstIndex(where: { $0.id == blockUUID }) else { return nil }

        let commentID = id ?? MarkdownComments.generateID(avoiding: MarkdownComments.existingIDs(in: rawText))
        guard MarkdownComments.isValidID(commentID) else { return nil }

        let copy = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: blockEntry.range))
        let localStart = sel.location - blockEntry.range.location
        let localEnd = NSMaxRange(sel) - blockEntry.range.location
        guard localStart >= 0, localEnd <= copy.length, localEnd > localStart else { return nil }

        let blockKind = copy.attribute(HBKey.kind, at: localStart, effectiveRange: nil) as? String ?? "paragraph"
        let isHeading = blockKind == "heading"

        // Helper to inspect inline styles on visible characters so markers sit outside whole-span formatting
        // (`<!--c:ID-->**bold**<!--/c:ID-->`) and inside partial-span formatting (`**very <!--c:ID-->bold<!--/c:ID-->**`).
        func isHiddenOrMarker(_ idx: Int) -> Bool {
            if (copy.attribute(HBKey.marker, at: idx, effectiveRange: nil) as? Int ?? 0) > 0 { return true }
            if let mark = copy.attribute(HBKey.tag, at: idx, effectiveRange: nil) as? InlineTagMark, mark.neverShow { return true }
            return false
        }
        func visibleIndexBefore(_ pos: Int) -> Int? {
            var i = pos - 1
            while i >= 0 {
                if !isHiddenOrMarker(i) { return i }
                i -= 1
            }
            return nil
        }
        func visibleIndexAtOrAfter(_ pos: Int, limit: Int) -> Int? {
            var i = pos
            while i < limit {
                if !isHiddenOrMarker(i) { return i }
                i += 1
            }
            return nil
        }
        func visibleIndexBeforeInRange(_ pos: Int, floor: Int) -> Int? {
            var i = pos - 1
            while i >= floor {
                if !isHiddenOrMarker(i) { return i }
                i -= 1
            }
            return nil
        }

        let beforeIdx = visibleIndexBefore(localStart)
        let firstIdx = visibleIndexAtOrAfter(localStart, limit: localEnd) ?? localStart
        let lastIdx = visibleIndexBeforeInRange(localEnd, floor: localStart) ?? (localEnd - 1)
        let afterIdx = visibleIndexAtOrAfter(localEnd, limit: copy.length)

        func styleFlags(at idx: Int) -> (bold: Bool, italic: Bool, strike: Bool, link: String?, ref: ReferenceMark?) {
            let attrs = copy.attributes(at: idx, effectiveRange: nil)
            let fromTag = attrs[HBKey.fromTag] as? Int ?? 0
            let font = attrs[.font] as? NSFont
            let traits = font.map { NSFontManager.shared.traits(of: $0) } ?? []
            let bold = (isHeading ? (attrs[HBKey.strong] as? Bool) == true : traits.contains(.boldFontMask))
                && (fromTag & TagEffect.bold == 0)
            let italic = traits.contains(.italicFontMask) && (fromTag & TagEffect.italic == 0)
            let strike = ((attrs[.strikethroughStyle] as? Int) ?? 0) != 0 && (fromTag & TagEffect.strike == 0)
            let link = (fromTag & TagEffect.link == 0)
                ? ((attrs[.link] as? String) ?? (attrs[.link] as? URL)?.absoluteString)
                : nil
            let ref = attrs[HBKey.reference] as? ReferenceMark
            return (bold, italic, strike, link, ref)
        }

        let beforeStyle = beforeIdx.map(styleFlags(at:))
        let firstStyle = styleFlags(at: firstIdx)
        let lastStyle = styleFlags(at: lastIdx)
        let afterStyle = afterIdx.map(styleFlags(at:))

        // Check whether every visible char in the selection shares each inline style.
        var allBold = true, allItalic = true, allStrike = true
        let candidateLink = firstStyle.link
        let candidateRef = firstStyle.ref
        var allSameLink = candidateLink != nil
        var allSameRef = candidateRef != nil
        for i in localStart..<localEnd where !isHiddenOrMarker(i) {
            let s = styleFlags(at: i)
            if !s.bold { allBold = false }
            if !s.italic { allItalic = false }
            if !s.strike { allStrike = false }
            if s.link != candidateLink { allSameLink = false }
            if s.ref !== candidateRef { allSameRef = false }
        }

        let wholeBoldInside = allBold && (beforeStyle?.bold == true || afterStyle?.bold == true)
        let openBold = wholeBoldInside || (beforeStyle?.bold == true && firstStyle.bold)
        let closeBold = wholeBoldInside || (lastStyle.bold && afterStyle?.bold == true)

        let wholeItalicInside = allItalic && (beforeStyle?.italic == true || afterStyle?.italic == true)
        let openItalic = wholeItalicInside || (beforeStyle?.italic == true && firstStyle.italic)
        let closeItalic = wholeItalicInside || (lastStyle.italic && afterStyle?.italic == true)

        let wholeStrikeInside = allStrike && (beforeStyle?.strike == true || afterStyle?.strike == true)
        let openStrike = wholeStrikeInside || (beforeStyle?.strike == true && firstStyle.strike)
        let closeStrike = wholeStrikeInside || (lastStyle.strike && afterStyle?.strike == true)

        let wholeLinkInside = allSameLink && (beforeStyle?.link == candidateLink || afterStyle?.link == candidateLink)
        let openLink: String? = wholeLinkInside ? candidateLink : (beforeStyle?.link == firstStyle.link ? firstStyle.link : nil)
        let closeLink: String? = wholeLinkInside ? candidateLink : (afterStyle?.link == lastStyle.link ? lastStyle.link : nil)

        let wholeRefInside = allSameRef && (beforeStyle?.ref === candidateRef || afterStyle?.ref === candidateRef)
        let openRef: ReferenceMark? = wholeRefInside ? candidateRef : (beforeStyle?.ref === firstStyle.ref ? firstStyle.ref : nil)
        let closeRef: ReferenceMark? = wholeRefInside ? candidateRef : (afterStyle?.ref === lastStyle.ref ? lastStyle.ref : nil)

        let structuralKeys: [NSAttributedString.Key] = [
            HBKey.block, HBKey.kind, HBKey.level, HBKey.part, HBKey.depth, HBKey.ordered, HBKey.checked
        ]

        func markerAttrs(from idx: Int, mark: InlineTagMark, bold: Bool, italic: Bool, strike: Bool,
                         link: String?, ref: ReferenceMark?) -> [NSAttributedString.Key: Any] {
            let source = copy.attributes(at: idx, effectiveRange: nil)
            var attrs: [NSAttributedString.Key: Any] = [HBKey.tag: mark]
            for key in structuralKeys {
                if let value = source[key] { attrs[key] = value }
            }
            var font = NSFont.systemFont(ofSize: Typography.body(zoom), weight: (!isHeading && bold) ? .bold : .regular)
            if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            attrs[.font] = font
            if isHeading && bold { attrs[HBKey.strong] = true }
            if strike { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link { attrs[.link] = link }
            if let ref { attrs[HBKey.reference] = ref }
            return attrs
        }

        let openMark = InlineTagMark()
        openMark.commentMarker = (id: commentID, closing: false)
        let closeMark = InlineTagMark()
        closeMark.commentMarker = (id: commentID, closing: true)

        let openAttr = NSAttributedString(
            string: "<!--c:\(commentID)-->",
            attributes: markerAttrs(from: firstIdx, mark: openMark, bold: openBold, italic: openItalic,
                                    strike: openStrike, link: openLink, ref: openRef)
        )
        let closeAttr = NSAttributedString(
            string: "<!--/c:\(commentID)-->",
            attributes: markerAttrs(from: lastIdx, mark: closeMark, bold: closeBold, italic: closeItalic,
                                    strike: closeStrike, link: closeLink, ref: closeRef)
        )

        // Insert closing marker first so `localStart` stays valid.
        copy.insert(closeAttr, at: localEnd)
        copy.insert(openAttr, at: localStart)

        guard let rebuilt = MarkdownBridge.rebuildBlock(
            copy,
            range: NSRange(location: 0, length: copy.length),
            id: blockUUID,
            previous: document.blocks[blockIndex],
            shown: shown.runs[blockEntry.id]
        ) else { return nil }

        // Prefer byte-exact insertion into the original block source so untouched Markdown syntax inside the
        // same block (_em_, __strong__, * lists, setext headings, hard wraps) stays byte-for-byte unchanged.
        let updated: String
        if let rawRange = Self.rawCommentRange(
            for: rebuilt,
            commentID: commentID,
            blockID: blockUUID,
            in: document,
            rawText: rawText
        ) {
            updated = MarkdownComments.add(
                in: rawText,
                range: rawRange,
                text: body,
                author: author,
                date: date,
                timeZone: timeZone,
                id: commentID
            ).text
        } else {
            var blocks = document.blocks
            blocks[blockIndex] = rebuilt
            let updatedDoc = MDDocument(blocks: blocks, sources: document.sources, layout: document.layout)
            var withMarkers = MarkdownSerializer.serializeDocument(updatedDoc)
            let bareOpen = "<!--c:\(commentID)-->"
            if !withMarkers.contains(MarkdownComments.lineStartShield + bareOpen),
               let openPos = withMarkers.range(of: bareOpen),
               MarkdownComments.needsLineStartShield(at: openPos.lowerBound, in: withMarkers) {
                withMarkers.insert(contentsOf: MarkdownComments.lineStartShield, at: openPos.lowerBound)
            }
            updated = MarkdownComments.appendEntry(
                to: withMarkers,
                id: commentID,
                text: body,
                author: author,
                date: date,
                timeZone: timeZone
            )
        }

        applyDocumentEdit(updated, name: "Add Comment")
        return commentID
    }

    /// Aligns the marker positions from `rebuilt` onto `blockID`'s untouched original source in `rawText`,
    /// preserving `_em_`, `__strong__`, `* ` list bullets, setext underlines, escapes, and hard wraps byte-for-byte.
    private static func rawCommentRange(for rebuilt: MDBlock, commentID: String, blockID: UUID,
                                        in document: MDDocument, rawText: String) -> Range<String.Index>? {
        let openTag = "<!--c:\(commentID)-->"
        let shieldedOpen = MarkdownComments.lineStartShield + openTag
        let closeTag = "<!--/c:\(commentID)-->"
        let shieldedClose = MarkdownComments.lineStartShield + closeTag
        let freshWithMarkers = MarkdownSerializer.serialize([rebuilt])
        guard let openPos = freshWithMarkers.range(of: shieldedOpen) ?? freshWithMarkers.range(of: openTag),
              let closePos = freshWithMarkers.range(of: shieldedClose, range: openPos.upperBound..<freshWithMarkers.endIndex)
                  ?? freshWithMarkers.range(of: closeTag, range: openPos.upperBound..<freshWithMarkers.endIndex) else {
            return nil
        }
        let freshPrefix = String(freshWithMarkers[..<openPos.lowerBound])
        let freshSelected = String(freshWithMarkers[openPos.upperBound..<closePos.lowerBound])
        let freshSuffix = String(freshWithMarkers[closePos.upperBound...])
        guard !freshSelected.isEmpty else { return nil }

        let ranges = MarkdownSerializer.sourceRanges(document)
        guard let blockNSRange = ranges[blockID],
              let blockRange = Range(blockNSRange, in: rawText) else { return nil }

        // Map LF-normalized characters of the block's raw source back to exact `String.Index` positions in `rawText`.
        var rawChars: [Character] = []
        var rawStarts: [String.Index] = []
        var rawEnds: [String.Index] = []
        var idx = blockRange.lowerBound
        while idx < blockRange.upperBound {
            let next = rawText.index(after: idx)
            let ch = rawText[idx]
            if ch == "\r\n" {
                rawChars.append("\n")
                rawStarts.append(idx)
                rawEnds.append(next)
            } else {
                rawChars.append(ch)
                rawStarts.append(idx)
                rawEnds.append(next)
            }
            idx = next
        }

        var freshPlain = freshPrefix + freshSelected + freshSuffix
        var openOffset = freshPrefix.count
        var closeOffset = openOffset + freshSelected.count

        // Handle setext headings (`Title\n===` or `Title\n---`): strip the underline from the alignment slice
        // and strip `# ` from `freshPlain` so the heading's own words align 1-to-1.
        var rawLimit = rawChars.count
        if case .heading(_, let level, _) = rebuilt, level <= 2,
           let lastNL = rawChars.lastIndex(of: "\n") {
            let tail = String(rawChars[(lastNL + 1)...]).trimmingCharacters(in: .whitespaces)
            let isSetext = !tail.isEmpty && (tail.allSatisfy { $0 == "=" } || tail.allSatisfy { $0 == "-" })
            let hashes = String(repeating: "#", count: level) + " "
            if isSetext, freshPlain.hasPrefix(hashes), openOffset >= hashes.count {
                freshPlain.removeFirst(hashes.count)
                openOffset -= hashes.count
                closeOffset -= hashes.count
                rawLimit = lastNL
            }
        }

        let freshChars = Array(freshPlain)
        let m = freshChars.count
        let n = rawLimit
        guard m > 0, n > 0, openOffset < closeOffset, closeOffset <= m else { return nil }
        // Bound DP memory/time for huge blocks.
        guard m * n <= 4_000_000 else { return nil }

        func score(_ a: Character, _ b: Character) -> Int {
            if a == b { return 4 }
            if (a == "*" && b == "_") || (a == "_" && b == "*") { return 3 }
            if (a == "-" && (b == "*" || b == "+")) || ((a == "*" || a == "+") && b == "-") { return 3 }
            if (a == "." && b == ")") || (a == ")" && b == ".") { return 3 }
            return -2
        }

        let strideLen = n + 1
        var dp = [Int](repeating: 0, count: (m + 1) * strideLen)
        var trace = [UInt8](repeating: 0, count: (m + 1) * strideLen) // 1=diag, 2=up(skip fresh), 3=left(skip raw)
        for i in 1...m {
            dp[i * strideLen] = -i
            trace[i * strideLen] = 2
        }
        for j in 1...n {
            dp[j] = -j
            trace[j] = 3
        }
        for i in 1...m {
            let fc = freshChars[i - 1]
            let row = i * strideLen
            let prevRow = (i - 1) * strideLen
            for j in 1...n {
                let diag = dp[prevRow + j - 1] + score(fc, rawChars[j - 1])
                let up = dp[prevRow + j] - 1
                let left = dp[row + j - 1] - 1
                if diag >= up && diag >= left {
                    dp[row + j] = diag
                    trace[row + j] = 1
                } else if up >= left {
                    dp[row + j] = up
                    trace[row + j] = 2
                } else {
                    dp[row + j] = left
                    trace[row + j] = 3
                }
            }
        }

        // Backtrack to map each fresh character index to its aligned raw character index (if matched).
        var freshToRaw = [Int?](repeating: nil, count: m)
        var i = m, j = n
        while i > 0 || j > 0 {
            let dir = trace[i * strideLen + j]
            if dir == 1 {
                freshToRaw[i - 1] = j - 1
                i -= 1
                j -= 1
            } else if dir == 2 {
                i -= 1
            } else {
                j -= 1
            }
        }

        guard let firstRawIdx = (openOffset..<closeOffset).compactMap({ freshToRaw[$0] }).first,
              let lastRawIdx = (openOffset..<closeOffset).compactMap({ freshToRaw[$0] }).last,
              firstRawIdx <= lastRawIdx else {
            return nil
        }

        let startIndex = rawStarts[firstRawIdx]
        let endIndex = rawEnds[lastRawIdx]
        guard startIndex < endIndex else { return nil }

        // Sanity check: rendered plain words of the mapped raw slice must match the selected plain words.
        func norm(_ s: String) -> String {
            s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
        let expectedPlain = norm(InlineParser.parse(freshSelected).plain)
        let mappedPlain = norm(InlineParser.parse(String(rawText[startIndex..<endIndex])).plain)
        guard expectedPlain == mappedPlain else { return nil }
        return startIndex..<endIndex
    }

    /// Opens the comment composer popover anchored at the current selection.
    func openCommentComposer() {
        guard let sel = commentableSelectionRange(), let textView else { return }
        activeCommentPopover?.close()
        activeCommentPopover = nil
        activeCommentID = nil

        let quoted = textView.readText(in: sel).text.trimmingCharacters(in: .whitespacesAndNewlines)
        let anchorRect: NSRect
        if let layout = textView.layoutManager, let container = textView.textContainer {
            let glyphs = layout.glyphRange(forCharacterRange: sel, actualCharacterRange: nil)
            let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
                .offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
            anchorRect = rect.isEmpty ? NSRect(x: textView.bounds.midX, y: textView.bounds.midY, width: 1, height: 1) : rect
        } else {
            anchorRect = NSRect(x: textView.bounds.midX, y: textView.bounds.midY, width: 1, height: 1)
        }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        let delegate = CommentPopoverDelegate { [weak self, weak popover] in
            guard let self else { return }
            if self.activeCommentPopover === popover {
                self.activeCommentPopover = nil
                self.activeCommentID = nil
            }
        }
        popover.delegate = delegate

        let controller = CommentComposerViewController(
            quotedWords: quoted,
            theme: theme,
            onSubmit: { [weak self, weak popover] text in
                guard let self else { return }
                _ = self.addComment(text: text)
                popover?.close()
            },
            onCancel: { [weak popover] in
                popover?.close()
            }
        )
        controller.popoverDelegateHolder = delegate
        popover.contentViewController = controller
        activeCommentPopover = popover
        popover.show(relativeTo: anchorRect, of: textView, preferredEdge: .maxY)
        controller.focusInput()
    }

    func closeCommentPopover() {
        activeCommentPopover?.close()
        activeCommentPopover = nil
        activeCommentID = nil
    }

    /// Author label shown in the app: `"You"` for the signed-in account's short name, otherwise verbatim.
    static func displayAuthor(_ author: String) -> String {
        author == NSUserName() ? "You" : author
    }

    /// Appends a reply to comment `id`, marking the window edited and registering one Undo step.
    @discardableResult
    func replyToComment(id: String, text: String, author: String = NSUserName(),
                        date: Date = Date(), timeZone: TimeZone = .current) -> Bool {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, kind == .markdown, !lossy else { return false }
        guard let updated = MarkdownComments.reply(
            in: rawText,
            id: id,
            text: body,
            author: author,
            date: date,
            timeZone: timeZone
        ) else { return false }
        applyDocumentEdit(updated, name: "Reply to Comment")
        return true
    }

    /// Resolves comment `id` (removes its markers, its entries, and the comments block when empty),
    /// marking the window edited and registering one Undo step.
    @discardableResult
    func resolveComment(id: String) -> Bool {
        guard kind == .markdown, !lossy else { return false }
        guard let updated = MarkdownComments.resolve(in: rawText, id: id) else { return false }
        if activeCommentID == id { closeCommentPopover() }
        textView?.setHoveredComment(nil)
        applyDocumentEdit(updated, name: "Resolve Comment")
        return true
    }
}

/// Keeps the popover delegate alive while the popover is shown and notifies the controller on close.
final class CommentPopoverDelegate: NSObject, NSPopoverDelegate {
    private let onClose: () -> Void
    init(onClose: @escaping () -> Void) { self.onClose = onClose }
    func popoverDidClose(_ notification: Notification) { onClose() }
}

/// Single/multi-line text view for comment and reply input: Return submits, Shift+Return inserts a newline, Escape cancels.
final class CommentInputTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    var placeholderText = "Add a comment…"
    var placeholderColor: NSColor = .secondaryLabelColor

    override func keyDown(with event: NSEvent) {
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 { // Escape
            onCancel?()
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            if mods.contains(.shift) {
                super.insertNewline(nil)
                return
            }
            if mods.isEmpty {
                onSubmit?()
                return
            }
        }
        super.keyDown(with: event)
    }

    override func doCommand(by commandSelector: Selector) {
        if !hasMarkedText(), commandSelector == #selector(cancelOperation(_:)) {
            onCancel?()
            return
        }
        super.doCommand(by: commandSelector)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty {
            let inset = textContainerInset
            let pad = textContainer?.lineFragmentPadding ?? 4
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? NSFont.systemFont(ofSize: 13),
                .foregroundColor: placeholderColor
            ]
            (placeholderText as NSString).draw(at: NSPoint(x: inset.width + pad, y: inset.height), withAttributes: attrs)
        }
    }
}

/// Popover content view controller for adding a new comment to selected words.
final class CommentComposerViewController: NSViewController, NSTextViewDelegate {
    private let quotedWords: String
    private let theme: HBTheme
    private let onSubmit: (String) -> Void
    private let onCancel: () -> Void
    var popoverDelegateHolder: CommentPopoverDelegate?

    private let inputView = CommentInputTextView()
    private let submitButton = NSButton()

    init(quotedWords: String, theme: HBTheme, onSubmit: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.quotedWords = quotedWords
        self.theme = theme
        self.onSubmit = onSubmit
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 170))
        root.wantsLayer = true
        root.layer?.backgroundColor = theme.paper.cgColor

        let quoteLabel = NSTextField(wrappingLabelWithString: "“\(quotedWords)”")
        quoteLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        quoteLabel.textColor = theme.muted
        quoteLabel.maximumNumberOfLines = 2
        quoteLabel.lineBreakMode = .byTruncatingTail
        quoteLabel.translatesAutoresizingMaskIntoConstraints = false

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = true
        scroll.backgroundColor = theme.codeBackground
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 6
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = theme.tableLine.cgColor
        scroll.translatesAutoresizingMaskIntoConstraints = false

        inputView.isRichText = false
        inputView.isEditable = true
        inputView.isSelectable = true
        inputView.allowsUndo = true
        inputView.drawsBackground = false
        inputView.font = NSFont.systemFont(ofSize: 13)
        inputView.textColor = theme.ink
        inputView.insertionPointColor = theme.accent
        inputView.placeholderText = "Add a comment…"
        inputView.placeholderColor = theme.muted.withAlphaComponent(0.75)
        inputView.textContainerInset = NSSize(width: 6, height: 6)
        inputView.isVerticallyResizable = true
        inputView.isHorizontallyResizable = false
        inputView.autoresizingMask = [.width]
        inputView.textContainer?.widthTracksTextView = true
        inputView.delegate = self
        inputView.onSubmit = { [weak self] in self?.submitIfReady() }
        inputView.onCancel = { [weak self] in self?.onCancel() }
        inputView.setAccessibilityLabel("Comment text")
        scroll.documentView = inputView

        let hint = NSTextField(labelWithString: "↩ post · ⇧↩ new line")
        hint.font = NSFont.systemFont(ofSize: 11)
        hint.textColor = theme.muted
        hint.translatesAutoresizingMaskIntoConstraints = false

        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed))
        cancelButton.bezelStyle = .rounded
        cancelButton.translatesAutoresizingMaskIntoConstraints = false

        submitButton.title = "Comment"
        submitButton.bezelStyle = .rounded
        submitButton.keyEquivalent = ""
        submitButton.target = self
        submitButton.action = #selector(submitPressed)
        submitButton.isEnabled = false
        submitButton.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(quoteLabel)
        root.addSubview(scroll)
        root.addSubview(hint)
        root.addSubview(cancelButton)
        root.addSubview(submitButton)

        NSLayoutConstraint.activate([
            quoteLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            quoteLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            quoteLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),

            scroll.topAnchor.constraint(equalTo: quoteLabel.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            scroll.heightAnchor.constraint(equalToConstant: 76),

            hint.centerYAnchor.constraint(equalTo: submitButton.centerYAnchor),
            hint.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),

            submitButton.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            submitButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            submitButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),

            cancelButton.centerYAnchor.constraint(equalTo: submitButton.centerYAnchor),
            cancelButton.trailingAnchor.constraint(equalTo: submitButton.leadingAnchor, constant: -8),
        ])

        view = root
    }

    func focusInput() {
        view.window?.makeFirstResponder(inputView)
    }

    func textDidChange(_ notification: Notification) {
        submitButton.isEnabled = !inputView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        inputView.needsDisplay = true
    }

    @objc private func submitPressed() {
        submitIfReady()
    }

    @objc private func cancelPressed() {
        onCancel()
    }

    private func submitIfReady() {
        let trimmed = inputView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSubmit(trimmed)
    }
}

/// Flipped container so scrollable comment threads lay out from top to bottom.
private final class FlippedStackHost: NSView {
    override var isFlipped: Bool { true }
}

/// Popover content view controller showing a comment thread (author, date, text), a reply field, and Resolve.
final class CommentThreadViewController: NSViewController, NSTextViewDelegate {
    private var comment: DocumentComment
    private let theme: HBTheme
    private let onReply: (String, @escaping (DocumentComment) -> Void) -> Void
    private let onResolve: () -> Void
    private let onCancel: () -> Void
    var popoverDelegateHolder: CommentPopoverDelegate?

    private let entriesScroll = NSScrollView()
    private let entriesHost = FlippedStackHost()
    private let entriesStack = NSStackView()
    private var entriesHeightConstraint: NSLayoutConstraint?
    private let replyView = CommentInputTextView()
    private let replyButton = NSButton()

    init(comment: DocumentComment, theme: HBTheme,
         onReply: @escaping (String, @escaping (DocumentComment) -> Void) -> Void,
         onResolve: @escaping () -> Void,
         onCancel: @escaping () -> Void) {
        self.comment = comment
        self.theme = theme
        self.onReply = onReply
        self.onResolve = onResolve
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let width: CGFloat = 340
        let root = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 260))
        root.wantsLayer = true
        root.layer?.backgroundColor = theme.paper.cgColor

        let quoted = comment.words ?? ""
        let quoteLabel = NSTextField(wrappingLabelWithString: quoted.isEmpty ? "Comment" : "“\(quoted)”")
        quoteLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        quoteLabel.textColor = theme.muted
        quoteLabel.maximumNumberOfLines = 2
        quoteLabel.lineBreakMode = .byTruncatingTail
        quoteLabel.translatesAutoresizingMaskIntoConstraints = false

        let topRule = NSBox()
        topRule.boxType = .custom
        topRule.borderWidth = 0
        topRule.fillColor = theme.tableLine
        topRule.translatesAutoresizingMaskIntoConstraints = false

        entriesScroll.hasVerticalScroller = true
        entriesScroll.autohidesScrollers = true
        entriesScroll.borderType = .noBorder
        entriesScroll.drawsBackground = false
        entriesScroll.translatesAutoresizingMaskIntoConstraints = false

        entriesStack.orientation = .vertical
        entriesStack.alignment = .leading
        entriesStack.spacing = 10
        entriesStack.translatesAutoresizingMaskIntoConstraints = false

        entriesHost.translatesAutoresizingMaskIntoConstraints = false
        entriesHost.addSubview(entriesStack)
        entriesScroll.documentView = entriesHost

        let replyScroll = NSScrollView()
        replyScroll.hasVerticalScroller = true
        replyScroll.borderType = .noBorder
        replyScroll.drawsBackground = true
        replyScroll.backgroundColor = theme.codeBackground
        replyScroll.wantsLayer = true
        replyScroll.layer?.cornerRadius = 6
        replyScroll.layer?.borderWidth = 1
        replyScroll.layer?.borderColor = theme.tableLine.cgColor
        replyScroll.translatesAutoresizingMaskIntoConstraints = false

        replyView.isRichText = false
        replyView.isEditable = true
        replyView.isSelectable = true
        replyView.allowsUndo = true
        replyView.drawsBackground = false
        replyView.font = NSFont.systemFont(ofSize: 13)
        replyView.textColor = theme.ink
        replyView.insertionPointColor = theme.accent
        replyView.placeholderText = "Reply…"
        replyView.placeholderColor = theme.muted.withAlphaComponent(0.75)
        replyView.textContainerInset = NSSize(width: 6, height: 6)
        replyView.isVerticallyResizable = true
        replyView.isHorizontallyResizable = false
        replyView.autoresizingMask = [.width]
        replyView.textContainer?.widthTracksTextView = true
        replyView.delegate = self
        replyView.onSubmit = { [weak self] in self?.submitReply() }
        replyView.onCancel = { [weak self] in self?.onCancel() }
        replyView.setAccessibilityLabel("Reply text")
        replyScroll.documentView = replyView

        let resolveButton = NSButton(title: "Resolve", target: self, action: #selector(resolvePressed))
        resolveButton.bezelStyle = .rounded
        resolveButton.translatesAutoresizingMaskIntoConstraints = false

        replyButton.title = "Reply"
        replyButton.bezelStyle = .rounded
        replyButton.keyEquivalent = ""
        replyButton.target = self
        replyButton.action = #selector(replyPressed)
        replyButton.isEnabled = false
        replyButton.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(quoteLabel)
        root.addSubview(topRule)
        root.addSubview(entriesScroll)
        root.addSubview(replyScroll)
        root.addSubview(resolveButton)
        root.addSubview(replyButton)

        let heightConstraint = entriesScroll.heightAnchor.constraint(equalToConstant: 80)
        entriesHeightConstraint = heightConstraint

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: width),

            quoteLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            quoteLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            quoteLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),

            topRule.topAnchor.constraint(equalTo: quoteLabel.bottomAnchor, constant: 8),
            topRule.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            topRule.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            topRule.heightAnchor.constraint(equalToConstant: 1),

            entriesScroll.topAnchor.constraint(equalTo: topRule.bottomAnchor, constant: 10),
            entriesScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            entriesScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            heightConstraint,

            entriesHost.widthAnchor.constraint(equalTo: entriesScroll.contentView.widthAnchor),
            entriesStack.topAnchor.constraint(equalTo: entriesHost.topAnchor),
            entriesStack.leadingAnchor.constraint(equalTo: entriesHost.leadingAnchor),
            entriesStack.trailingAnchor.constraint(equalTo: entriesHost.trailingAnchor),
            entriesStack.bottomAnchor.constraint(equalTo: entriesHost.bottomAnchor),

            replyScroll.topAnchor.constraint(equalTo: entriesScroll.bottomAnchor, constant: 10),
            replyScroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            replyScroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            replyScroll.heightAnchor.constraint(equalToConstant: 56),

            resolveButton.topAnchor.constraint(equalTo: replyScroll.bottomAnchor, constant: 10),
            resolveButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            resolveButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),

            replyButton.centerYAnchor.constraint(equalTo: resolveButton.centerYAnchor),
            replyButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
        ])

        view = root
        rebuildEntries()
    }

    func reload(comment updated: DocumentComment) {
        comment = updated
        rebuildEntries()
        // Scroll to the newest reply.
        entriesHost.layoutSubtreeIfNeeded()
        entriesScroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, entriesHost.bounds.height - entriesScroll.contentView.bounds.height)))
        entriesScroll.reflectScrolledClipView(entriesScroll.contentView)
    }

    private func rebuildEntries() {
        for sub in entriesStack.arrangedSubviews {
            entriesStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        let contentWidth: CGFloat = 316
        for (idx, entry) in comment.entries.enumerated() {
            if idx > 0 {
                let divider = NSBox()
                divider.boxType = .custom
                divider.borderWidth = 0
                divider.fillColor = theme.tableLine.withAlphaComponent(0.6)
                divider.translatesAutoresizingMaskIntoConstraints = false
                entriesStack.addArrangedSubview(divider)
                NSLayoutConstraint.activate([
                    divider.widthAnchor.constraint(equalToConstant: contentWidth),
                    divider.heightAnchor.constraint(equalToConstant: 1),
                ])
            }
            let item = NSStackView()
            item.orientation = .vertical
            item.alignment = .leading
            item.spacing = 3
            item.translatesAutoresizingMaskIntoConstraints = false

            let meta = NSMutableAttributedString()
            meta.append(NSAttributedString(string: PageController.displayAuthor(entry.author), attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: theme.ink
            ]))
            meta.append(NSAttributedString(string: " · \(entry.date)", attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: theme.muted
            ]))
            let metaLabel = NSTextField(labelWithAttributedString: meta)
            metaLabel.lineBreakMode = .byTruncatingTail

            let bodyLabel = NSTextField(wrappingLabelWithString: entry.text)
            bodyLabel.font = NSFont.systemFont(ofSize: 13)
            bodyLabel.textColor = theme.ink
            bodyLabel.isSelectable = true
            bodyLabel.preferredMaxLayoutWidth = contentWidth

            item.addArrangedSubview(metaLabel)
            item.addArrangedSubview(bodyLabel)
            entriesStack.addArrangedSubview(item)
            item.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        }
        entriesHost.layoutSubtreeIfNeeded()
        let natural = entriesStack.fittingSize.height
        entriesHeightConstraint?.constant = min(max(natural, 44), 240)
    }

    func textDidChange(_ notification: Notification) {
        replyButton.isEnabled = !replyView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        replyView.needsDisplay = true
    }

    @objc private func replyPressed() {
        submitReply()
    }

    @objc private func resolvePressed() {
        onResolve()
    }

    private func submitReply() {
        let trimmed = replyView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onReply(trimmed) { [weak self] updated in
            guard let self else { return }
            self.replyView.string = ""
            self.replyButton.isEnabled = false
            self.replyView.needsDisplay = true
            self.reload(comment: updated)
        }
    }
}
