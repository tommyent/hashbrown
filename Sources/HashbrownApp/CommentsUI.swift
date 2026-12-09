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
    }

    func matches(_ other: CommentIconElement) -> Bool {
        commentID == other.commentID && words == other.words
    }

    override func accessibilityFrame() -> NSRect {
        MainActor.assumeIsolated {
            guard let textView, let window = textView.window,
                  let rect = textView.commentIconRect(for: commentID) else { return .zero }
            return window.convertToScreen(textView.convert(rect, to: nil))
        }
    }

    override func accessibilityPerformPress() -> Bool {
        MainActor.assumeIsolated {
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
        if page.theme.isDark {
            return emphasized ? 0.42 : 0.22
        }
        return emphasized ? 0.32 : 0.15
    }

    /// Line-by-line wash rects in view coordinates behind the commented words of `id`.
    func commentWashRects(for id: String) -> [NSRect] {
        guard let span = commentSpans.first(where: { $0.id == id }) else { return [] }
        return commentWashRects(for: span)
    }

    func commentWashRects(for span: CommentSpan) -> [NSRect] {
        guard let layoutManager, let textContainer, let storage = textStorage,
              span.textRange.length > 0, NSMaxRange(span.textRange) <= storage.length else { return [] }
        let glyphRange = layoutManager.glyphRange(forCharacterRange: span.textRange, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return [] }
        let origin = textContainerOrigin
        let fallbackFont = NSFont.systemFont(ofSize: HBMetrics.body(page?.zoom ?? 1))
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

    /// Draws the soft theme wash behind commented words and small comment icons in the right margin.
    func drawComments(in dirtyRect: NSRect, visible: NSRange) {
        guard let page, !commentSpans.isEmpty else { return }
        let theme = page.theme
        let zoom = page.zoom

        // 1. Soft wash behind commented words.
        for span in commentSpans where NSIntersectionRange(span.textRange, visible).length > 0 {
            let rects = commentWashRects(for: span)
            guard !rects.isEmpty else { continue }
            let alpha = commentWashAlpha(for: span.id)
            theme.primary.withAlphaComponent(alpha).setFill()
            let radius = 3 * zoom
            for rect in rects where rect.intersects(dirtyRect) {
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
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
            let words = page.comment(id: span.id)?.words ?? readText(in: span.textRange).text
            return CommentIconElement(textView: self, commentID: span.id, words: words)
        }
    }

    /// Opens the comment thread popover for `id` (implemented in Item 5).
    @discardableResult
    func openComment(id: String) -> Bool {
        false
    }
}
