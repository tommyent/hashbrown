import AppKit

/// Folding and line numbers for a JSON page (Fable F9: 9,000 fields with neither). The text is never changed: a folded
/// object's lines get no height and no glyphs (`HBTextView`'s layout delegate), and the gutter left of the text draws
/// the numbers and the fold triangles.
extension PageController {
    /// Folds or unfolds the object or array that opens on `line` (from 0).
    func toggleFold(line: Int) {
        guard jsonFolds.contains(where: { $0.openLine == line }) else { return }
        if foldedLines.contains(line) { foldedLines.remove(line) } else { foldedLines.insert(line) }
        applyFolds()
    }

    /// The fold opening on the caret's line, or else the innermost one the caret is in: folded with `fold`, else unfolded.
    func foldAtCaret(_ fold: Bool) {
        guard let textView, kind == .json else { return }
        let caret = textView.selectedRange().location
        let line = lineNumber(at: caret) - 1
        let here = jsonFolds.first { $0.openLine == line } ?? jsonFolds.last { NSLocationInRange(caret, $0.hidden) }
        guard let here, foldedLines.contains(here.openLine) != fold else { return }
        toggleFold(line: here.openLine)
    }

    func unfoldAll() {
        guard !foldedLines.isEmpty else { return }
        foldedLines = []
        applyFolds()
    }

    /// Unfolds whatever hides `range`: Find, a field jump and Show go to text that may be folded away.
    func unfold(containing range: NSRange) {
        let hiding = jsonFolds.filter {
            foldedLines.contains($0.openLine) && (NSIntersectionRange($0.hidden, range).length > 0 || NSLocationInRange(range.location, $0.hidden))
        }
        guard !hiding.isEmpty else { return }
        hiding.forEach { foldedLines.remove($0.openLine) }
        applyFolds()
    }

    /// The folded ranges the page leaves out, outermost only, in order.
    var hiddenRanges: [NSRange] {
        var ranges: [NSRange] = []
        for fold in jsonFolds where foldedLines.contains(fold.openLine) {
            if let last = ranges.last, NSMaxRange(fold.hidden) <= NSMaxRange(last) { continue }
            ranges.append(fold.hidden)
        }
        return ranges
    }

    /// Lays the page out again with the folds as they are now, the caret moved out of anything just hidden.
    func applyFolds() {
        guard let textView, let layout = textView.layoutManager, let storage = textView.textStorage else { return }
        textView.foldedRanges = hiddenRanges
        let all = NSRange(location: 0, length: storage.length)
        layout.invalidateGlyphs(forCharacterRange: all, changeInLength: 0, actualCharacterRange: nil)
        layout.invalidateLayout(forCharacterRange: all, actualCharacterRange: nil)
        let caret = textView.selectedRange().location
        if let hidden = textView.foldedRanges.first(where: { NSLocationInRange(caret, $0) }) {
            textView.setSelectedRange(NSRange(location: max(0, hidden.location - 1), length: 0))
        }
        textView.needsDisplay = true
    }

    /// Anchor each visible block in the serialized file. A widget occupies one row even when its source spans many.
    func markdownLineNumbers(ranges: [UUID: NSRange]?, view: NSTextView) -> [Int] {
        let file = ranges.map { (text: rawText, ranges: $0) } ?? MarkdownSerializer.documentTextAndRanges(document)
        let source = file.text as NSString
        var row = 0, offset = 0, number = 1
        var result: [Int] = []
        result.reserveCapacity(lineStarts.count)
        // Return leaves a blank row without a block until the first character is typed.
        func blanks(before end: Int, limit: Int) {
            while row < lineStarts.count && lineStarts[row] < end {
                result.append(min((result.last ?? 0) + 1, limit))
                row += 1
            }
        }
        for entry in shown.order {
            guard let id = UUID(uuidString: entry.id), let range = file.ranges[id] else { continue }
            while offset < range.location {
                if source.character(at: offset) == 10 { number += 1 }
                offset += 1
            }
            blanks(before: entry.range.location, limit: number - 1)
            var offsets: [Int] = []
            if entry.range.length > 0, view.textStorage?.attribute(HBKey.part, at: entry.range.location, effectiveRange: nil) != nil {
                let raw = source.substring(with: range).replacingOccurrences(of: "\r\n", with: "\n")
                if let original = document.sources[id], raw == original.raw {
                    offsets = original.quoteOffsets
                } else {
                    let parser = BlockParser(lines: raw.components(separatedBy: "\n"))
                    if let quote = parser.parse().first { offsets = parser.quoteOffsets[quote.id] ?? [] }
                }
            }
            var visible = number, child = -1
            var previous: [Int]?
            while row < lineStarts.count && lineStarts[row] < NSMaxRange(entry.range) {
                let start = lineStarts[row]
                let part = offsets.isEmpty ? nil : view.textStorage?.attribute(HBKey.part, at: start, effectiveRange: nil) as? [Int]
                if start == entry.range.location || (part != nil && part != previous) {
                    child += 1
                    if offsets.indices.contains(child) { visible = number + offsets[child] }
                    if view.textStorage?.attribute(HBKey.kind, at: start, effectiveRange: nil) as? String == "code" {
                        visible += 1 // The opening fence isn't drawn.
                    }
                } else if start > 0, view.textStorage?.attribute(HBKey.shownForTag, at: start - 1, effectiveRange: nil) == nil {
                    visible += 1
                }
                previous = part
                result.append(visible)
                row += 1
            }
        }
        blanks(before: Int.max, limit: Int.max)
        return result
    }

    func lineNumber(at index: Int) -> Int {
        let row = lineIndex(at: index)
        return sourceLines.isEmpty ? row + 1 : sourceLines[row]
    }

    fileprivate func lineIndex(at index: Int) -> Int {
        var low = 0, high = lineStarts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if lineStarts[middle] <= index { low = middle } else { high = middle - 1 }
        }
        return low
    }
}

extension HBTextView {
    /// Whether `index` is in a folded range (`foldedRanges` is in order and doesn't overlap).
    func isFolded(_ index: Int) -> Bool {
        var low = 0, high = foldedRanges.count - 1
        while low <= high {
            let middle = (low + high) / 2
            let range = foldedRanges[middle]
            if index < range.location { high = middle - 1 } else if index >= NSMaxRange(range) { low = middle + 1 } else { return true }
        }
        return false
    }

    /// Leave space between the numbers and the JSON triangles or Markdown change bars.
    var numberGutter: CGFloat {
        guard let page, !page.lineStarts.isEmpty else { return 0 }
        let digits = CGFloat(String(page.sourceLines.last ?? page.lineStarts.count).count)
        return ceil(digits * 7.2 * page.zoom + (page.kind == .json ? 30 * page.zoom : 34))
    }

    /// The line numbers and fold triangles beside the lines in `rect`, and a folded object's closing ("… },") after
    /// its opening line.
    func drawNumberGutter(in rect: NSRect) {
        guard let page, let layoutManager, let textContainer, !page.lineStarts.isEmpty else { return }
        let origin = textContainerOrigin
        let zoom = page.zoom
        let glyphs = layoutManager.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: textContainer)
        let number: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11 * zoom, weight: .regular), .foregroundColor: page.theme.muted]
        let closing: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: HBMetrics.body(zoom) * 0.9, weight: .regular), .foregroundColor: page.theme.muted]
        let folds = Dictionary(page.jsonFolds.map { ($0.openLine, $0) }, uniquingKeysWith: { first, _ in first })
        let right = origin.x - (page.kind == .json ? 8 * zoom : 24)
        let relative = page.kind != .json && Typography.current.lineNumbers == .relative
        let current = page.lineNumber(at: selectedRange().location)
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, used, _, range, _ in
            guard fragment.height > 0 else { return }
            let start = layoutManager.characterIndexForGlyph(at: range.location)
            let row = page.lineIndex(at: start)
            // A wrapped line's later parts get no number.
            guard page.lineStarts[row] == start else { return }
            let line = page.sourceLines.isEmpty ? row + 1 : page.sourceLines[row]
            guard line > 0 else { return }
            if row > 0 && !page.sourceLines.isEmpty && page.sourceLines[row - 1] == line { return }
            let value = relative && line != current ? abs(line - current) : line
            let label = NSAttributedString(string: "\(value)", attributes: number)
            let size = label.size()
            let y = origin.y + fragment.minY + (fragment.height - size.height) / 2
            label.draw(at: NSPoint(x: right - size.width, y: y))
            guard let fold = folds[line - 1] else { return }
            let folded = page.foldedLines.contains(fold.openLine)
            page.theme.muted.setFill()
            Self.triangle(folded: folded, in: NSRect(x: right - size.width - 14 * zoom, y: origin.y + fragment.midY - 4 * zoom, width: 8 * zoom, height: 8 * zoom)).fill()
            if folded {
                let tail = NSAttributedString(string: " … " + fold.closing, attributes: closing)
                tail.draw(at: NSPoint(x: origin.x + used.maxX, y: origin.y + fragment.minY + (fragment.height - tail.size().height) / 2))
            }
        }
    }

    /// ▸ when folded, ▾ when open.
    static func triangle(folded: Bool, in box: NSRect) -> NSBezierPath {
        let path = NSBezierPath()
        if folded {
            path.move(to: NSPoint(x: box.minX, y: box.minY))
            path.line(to: NSPoint(x: box.maxX, y: box.midY))
            path.line(to: NSPoint(x: box.minX, y: box.maxY))
        } else {
            path.move(to: NSPoint(x: box.minX, y: box.minY))
            path.line(to: NSPoint(x: box.maxX, y: box.minY))
            path.line(to: NSPoint(x: box.midX, y: box.maxY))
        }
        path.close()
        return path
    }

    /// The fold a click in the gutter, or on a folded object's closing after its line, is for.
    func foldLine(at point: NSPoint) -> Int? {
        guard let page, page.kind == .json, let layoutManager, let textContainer else { return nil }
        let origin = textContainerOrigin
        let inside = NSPoint(x: max(0, point.x - origin.x), y: point.y - origin.y)
        let glyph = layoutManager.glyphIndex(for: inside, in: textContainer)
        let used = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        let line = page.lineNumber(at: layoutManager.characterIndexForGlyph(at: glyph)) - 1
        guard let fold = page.jsonFolds.first(where: { $0.openLine == line }) else { return nil }
        let inGutter = point.x < origin.x && point.x >= origin.x - numberGutter
        let onClosing = page.foldedLines.contains(line) && point.x > origin.x + used.maxX
        return inGutter || onClosing ? fold.openLine : nil
    }
}
