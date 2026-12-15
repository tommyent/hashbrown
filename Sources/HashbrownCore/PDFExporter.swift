import Foundation
#if canImport(AppKit)
import AppKit
import CoreText
import PDFKit

public enum PDFExporter {
    public static let pageSize = CGSize(width: 612, height: 792)
    public static let margin: CGFloat = 64

    public static func document(text: String, filename: String?, baseURL: URL? = nil, theme: HBTheme = .paper) -> PDFDocument {
        let prepared = FilePrep.prepare(data: Data(text.utf8), filename: filename)
        return document(prepared: prepared, baseURL: baseURL, theme: theme)
    }

    /// Paper by default: print and export are for paper, and full-bleed dark pages waste ink.
    public static func document(prepared: PreparedFile, baseURL: URL?, theme: HBTheme = .paper, quickLook: Bool = false) -> PDFDocument {
        switch prepared.kind {
        case .markdown:
            return renderMarkdown(MDDocument.parse(MarkdownComments.strippingComments(from: prepared.text)), theme: theme, baseURL: baseURL, quickLook: quickLook)
        case .csv:
            let table = CSVTable.parse(prepared.text)
            return renderCSV(table, theme: theme)
        default:
            return renderPlain(prepared.text, theme: theme, mono: prepared.kind != .plain, language: language(of: prepared.kind))
        }
    }

    private static func language(of kind: FileKind) -> String? {
        switch kind {
        case .json: return "json"
        case .html: return "html"
        case .yaml: return "yaml"
        case .code(let language): return language
        default: return nil
        }
    }

    /// `quickLook`: drawn for Quick Look, whose sandbox may not let it read the pictures beside the file.
    public static func renderMarkdown(_ document: MDDocument, theme: HBTheme, baseURL: URL?, quickLook: Bool = false) -> PDFDocument {
        let writer = PDFWriter(theme: theme)
        writer.quickLook = quickLook
        let blocks = document.visibleBlocks
        for (index, block) in blocks.enumerated() {
            let next = index + 1 < blocks.count ? blocks[index + 1] : nil
            writer.draw(block, next: next, baseURL: baseURL)
            writer.gap(10)
        }
        return writer.finish()
    }

    private static func renderPlain(_ text: String, theme: HBTheme, mono: Bool, language: String?) -> PDFDocument {
        let writer = PDFWriter(theme: theme)
        let font = mono
            ? NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            : NSFont.systemFont(ofSize: 12)
        let attr = NSMutableAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: theme.ink
        ])
        if let language, text.utf8.count < 400_000 { colour(attr, text: text, language: language, theme: theme) }
        writer.drawAttributed(attr, width: writer.contentWidth)
        return writer.finish()
    }

    private static func renderCSV(_ table: CSVTable, theme: HBTheme) -> PDFDocument {
        let writer = PDFWriter(theme: theme)
        writer.drawCSV(table.rows)
        return writer.finish()
    }

    /// Colours `attr`, made from `text`, with the highlighter's spans, which count characters. Each character's UTF-16
    /// place is found once: finding it again for every span copied the text each time (95 s for a 191 KB JSON file).
    static func colour(_ attr: NSMutableAttributedString, text: String, language: String, theme: HBTheme) {
        var offsets = [0]
        offsets.reserveCapacity(text.count + 1)
        for character in text { offsets.append(offsets[offsets.count - 1] + character.utf16.count) }
        for span in Highlighter.highlight(text, language: language) {
            guard span.start >= 0, span.end >= span.start, span.end < offsets.count else { continue }
            let range = NSRange(location: offsets[span.start], length: offsets[span.end] - offsets[span.start])
            if NSMaxRange(range) <= attr.length {
                attr.addAttribute(.foregroundColor, value: theme.color(for: span.kind), range: range)
            }
        }
    }
}

final class PDFWriter {
    let theme: HBTheme
    let contentWidth: CGFloat
    private let data = NSMutableData()
    private var consumer: CGDataConsumer!
    private var context: CGContext!
    private var cursor: CGFloat = 0
    private var pageOpen = false
    private let pageHeight: CGFloat
    private let margin: CGFloat

    /// Drawing for Quick Look: a picture it can't read is a box saying so, not a bare file name.
    var quickLook = false

    init(theme: HBTheme) {
        self.theme = theme
        self.margin = PDFExporter.margin
        self.pageHeight = PDFExporter.pageSize.height
        self.contentWidth = PDFExporter.pageSize.width - margin * 2
        consumer = CGDataConsumer(data: data as CFMutableData)!
        var box = CGRect(origin: .zero, size: PDFExporter.pageSize)
        context = CGContext(consumer: consumer, mediaBox: &box, nil)!
        beginPage()
    }

    func finish() -> PDFDocument {
        if pageOpen { context.endPDFPage() }
        context.closePDF()
        return PDFDocument(data: data as Data) ?? PDFDocument()
    }

    private func beginPage() {
        var box = CGRect(origin: .zero, size: PDFExporter.pageSize)
        let boxData = Data(bytes: &box, count: MemoryLayout<CGRect>.size) as CFData
        let info = [kCGPDFContextMediaBox: boxData] as CFDictionary
        context.beginPDFPage(info)
        context.setFillColor(theme.paper.cgColor)
        context.fill(box)
        pageOpen = true
        cursor = margin
    }

    private func newPage() {
        context.endPDFPage()
        beginPage()
    }

    func gap(_ amount: CGFloat) { cursor += amount }

    private var remaining: CGFloat { pageHeight - margin - cursor }
    /// How far text inside a quote or callout sits in from its bar.
    private var inset: CGFloat = 0

    private func ensure(_ height: CGFloat) {
        if cursor > margin && height > remaining {
            newPage()
        }
    }

    func draw(_ block: MDBlock, next: MDBlock?, baseURL: URL?) {
        switch block {
        case .heading(_, let level, let inlines):
            let attr = attributed(inlines, size: HBMetrics.heading(level, zoom: 1) * 0.72, bold: true)
            let lineHeight = measure(attr).height
            var keep: CGFloat = lineHeight + 18 + 24
            // Keep a heading with its table or with a diagram that can fit beneath it on a fresh page.
            if case .table(_, _, let header, let rows)? = next {
                keep = min(keep + tableLead(header: header, rows: rows), pageHeight - margin * 2)
            } else if case .code(_, let language, let source)? = next, language?.lowercased() == "mermaid" {
                let height = MermaidArtist.height(MermaidDiagram.parse(source), width: contentWidth - inset, scale: 1)
                let together = lineHeight + 18 + height
                if together <= pageHeight - margin * 2 { keep = max(keep, together) }
            }
            if remaining < keep && cursor > margin { newPage() }
            drawAttributed(attr, width: contentWidth)
            cursor += 4
        case .paragraph(_, let inlines):
            drawAttributed(attributed(inlines, size: 12, bold: false), width: contentWidth)
        case .quote(_, let blocks):
            drawBar(blocks, color: theme.quoteBar, baseURL: baseURL)
        case .callout(_, let kind, let title, let blocks):
            let color = theme.calloutColor(kind)
            let titleAttr = NSAttributedString(string: title, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: color
            ])
            ensure(22)
            let saved = cursor
            let x = margin + inset
            inset += 14
            drawAttributed(titleAttr, width: contentWidth)
            for child in blocks {
                draw(child, next: nil, baseURL: baseURL)
            }
            inset -= 14
            strokeBar(x: x, y: saved, height: max(16, cursor - saved), color: color)
        case .code(_, let language, let text):
            // A diagram as the page draws it: Quick Look showed its source, though the window drew it.
            if language?.lowercased() == "mermaid" { drawDiagram(MermaidDiagram.parse(text)) } else { drawCode(text, language: language) }
        case .table(_, let align, let header, let rows):
            if let pictured = HTMLContent.pictured(align: align, header: header, rows: rows) {
                drawHTML([pictured], baseURL: baseURL)
            } else {
                drawTable(align: align, header: header, rows: rows)
            }
        case .image(_, let alt, let url):
            drawImage(url: url, alt: MarkdownComments.strippingComments(from: alt), baseURL: baseURL)
        case .math(_, let latex):
            let image = MathRenderer.image(latex: latex, fontSize: 16, color: theme.ink, display: true)
            drawImage(image, maxWidth: contentWidth * 0.9)
        case .list(_, let ordered, let start, let items):
            drawList(items, ordered: ordered, start: start, depth: 0)
        case .rule:
            ensure(12)
            let y = pageHeight - cursor - 6
            context.setStrokeColor(theme.rule.cgColor)
            context.setLineWidth(1)
            context.move(to: CGPoint(x: margin, y: y))
            context.addLine(to: CGPoint(x: margin + contentWidth, y: y))
            context.strokePath()
            cursor += 12
        case .html(_, let source):
            drawHTML(HTMLContent.flow(source), baseURL: baseURL)
        }
    }

    // MARK: HTML

    /// HTML's pieces down the page from the cursor, each kept whole on a page; a table breaks between rows.
    private func drawHTML(_ flow: [HTMLFlow], baseURL: URL?) {
        let x = margin + inset
        let width = contentWidth - inset
        for (index, item) in flow.enumerated() {
            if index > 0 { cursor += 8 }
            if case .table(let rows, let align) = item {
                let columns = HTMLDrawing.columns(rows, width: width)
                for row in rows {
                    ensure(htmlRow(row, columns: columns, x: x, top: cursor, align: align, baseURL: baseURL, draw: false))
                    cursor += htmlRow(row, columns: columns, x: x, top: cursor, align: align, baseURL: baseURL, draw: true)
                }
            } else {
                ensure(html(item, x: x, top: cursor, width: width, baseURL: baseURL, draw: false))
                cursor += html(item, x: x, top: cursor, width: width, baseURL: baseURL, draw: true)
            }
        }
        cursor += 2
    }

    /// Draws HTML's pieces from `top` down, `width` wide, or only measures them. Returns their height.
    /// shortcut: a piece taller than what's left of the page moves to the next page whole, and one taller than
    /// a page runs off it; break text and cells across pages if READMEs with page-long HTML show up.
    private func html(_ flow: [HTMLFlow], x: CGFloat, top: CGFloat, width: CGFloat, baseURL: URL?, draw: Bool) -> CGFloat {
        var y = top
        for (index, item) in flow.enumerated() {
            if index > 0 { y += 6 }
            y += html(item, x: x, top: y, width: width, baseURL: baseURL, draw: draw)
        }
        return y - top
    }

    private func html(_ item: HTMLFlow, x: CGFloat, top: CGFloat, width: CGFloat, baseURL: URL?, draw: Bool) -> CGFloat {
        func flush(_ align: Align?) -> CGFloat { align == .center ? 0.5 : align == .right ? 1 : 0 }
        func text(_ runs: [HTMLRun], heading: Int, at x: CGFloat, top: CGFloat, width: CGFloat, flush: CGFloat) -> CGFloat {
            let size = heading == 0 ? 12 : HBMetrics.heading(heading, zoom: 1) * 0.72
            return lines(HTMLDrawing.attributed(runs, size: size, bold: heading > 0, theme: theme), x: x, top: top, width: width, flush: flush, draw: draw)
        }
        switch item {
        case .text(let runs, let align, let heading):
            return text(runs, heading: heading, at: x, top: top, width: width, flush: flush(align))
        case .pictures(let pictures, let align):
            // A picture that can't be loaded (it's on the web, or missing) has a stand-in: its alt text, or in Quick Look a box.
            let loaded = pictures.map { loadImage(url: $0.source(dark: theme.isDark), baseURL: baseURL) }
            let sizes = zip(pictures, loaded).map { picture, image -> CGSize in
                image.map { HTMLDrawing.size(of: picture, natural: $0.size, within: width) } ?? standInSize(picture, width: width)
            }
            let (frames, height) = HTMLDrawing.rows(sizes, width: width, align: align)
            guard draw else { return height }
            for (index, frame) in frames.enumerated() {
                let rect = CGRect(x: x + frame.minX, y: pageHeight - top - frame.maxY, width: frame.width, height: frame.height)
                if let image = loaded[index], let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    context.draw(cg, in: rect)
                } else {
                    drawStandIn(alt: pictures[index].alt, source: pictures[index].source, in: rect)
                }
            }
            return height
        case .table(let rows, let align):
            let columns = HTMLDrawing.columns(rows, width: width)
            var y = top
            for row in rows { y += htmlRow(row, columns: columns, x: x, top: y, align: align, baseURL: baseURL, draw: draw) }
            return y - top
        case .details(let summary, let body, _):
            // A preview can't be clicked, so what's folded away on the page is laid open here.
            var y = top + text([HTMLRun(text: "▾ ")] + summary, heading: 0, at: x, top: top, width: width, flush: 0)
            if !body.isEmpty { y += 4 + html(body, x: x + 14, top: y + 4, width: width - 14, baseURL: baseURL, draw: draw) }
            return y - top
        case .list(let items, let ordered):
            var y = top
            for (index, item) in items.enumerated() {
                if index > 0 { y += 3 }
                _ = text([HTMLRun(text: ordered ? "\(index + 1)." : "•")], heading: 0, at: x, top: y, width: 18, flush: 0)
                y += max(14, html(item, x: x + 18, top: y, width: width - 18, baseURL: baseURL, draw: draw))
            }
            return y - top
        case .quote(let inner):
            let height = html(inner, x: x + 14, top: top, width: width - 14, baseURL: baseURL, draw: draw)
            if draw { strokeBar(x: x, y: top, height: max(16, height), color: theme.quoteBar) }
            return height
        case .code(let code):
            let attr = NSAttributedString(string: code, attributes: [.font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular), .foregroundColor: theme.codeInk])
            let height = lines(attr, x: x + 8, top: top + 6, width: width - 16, flush: 0, draw: false) + 12
            if draw {
                context.setFillColor(theme.codeBackground.cgColor)
                context.fill(CGRect(x: x, y: pageHeight - top - height, width: width, height: height))
                _ = lines(attr, x: x + 8, top: top + 6, width: width - 16, flush: 0, draw: true)
            }
            return height
        case .rule:
            if draw {
                context.setStrokeColor(theme.rule.cgColor)
                context.setLineWidth(1)
                context.move(to: CGPoint(x: x, y: pageHeight - top - 6))
                context.addLine(to: CGPoint(x: x + width, y: pageHeight - top - 6))
                context.strokePath()
            }
            return 12
        }
    }

    /// One row of an HTML table: each cell's content in its column, and the lines around the cells.
    private func htmlRow(_ row: [HTMLCell], columns: [CGFloat], x: CGFloat, top: CGFloat, align: Align?, baseURL: URL?, draw: Bool) -> CGFloat {
        let pad: CGFloat = 6
        var spans: [(cell: HTMLCell, x: CGFloat, width: CGFloat)] = []
        var column = 0
        var left = x
        for cell in row {
            let wide = columns[min(column, columns.count)..<min(column + cell.span, columns.count)].reduce(0, +)
            spans.append((cell, left, wide))
            left += wide
            column += cell.span
        }
        let heights = spans.map { html($0.cell.flow, x: $0.x + pad, top: top + pad, width: max(10, $0.width - pad * 2), baseURL: baseURL, draw: false) }
        let height = (heights.max() ?? 0) + pad * 2
        guard draw else { return height }
        for (index, span) in spans.enumerated() {
            let offset = span.cell.top ? 0 : (height - pad * 2 - heights[index]) / 2
            _ = html(span.cell.flow, x: span.x + pad, top: top + pad + offset, width: max(10, span.width - pad * 2), baseURL: baseURL, draw: true)
            // Set here, not once before the row: drawing a cell's text leaves its own color behind.
            context.setStrokeColor(theme.rule.cgColor)
            context.setLineWidth(0.5)
            context.stroke(CGRect(x: span.x, y: pageHeight - top - height, width: span.width, height: height))
        }
        return height
    }

    /// Text set line by line from `top`, each line flush left (0), centered (0.5) or right (1) in `width`.
    /// Returns the height; draws only if `draw`.
    private func lines(_ attr: NSAttributedString, x: CGFloat, top: CGFloat, width: CGFloat, flush: CGFloat, draw: Bool) -> CGFloat {
        guard attr.length > 0 else { return 0 }
        let typesetter = CTTypesetterCreateWithAttributedString(attr)
        var index = 0
        var y = top
        while index < attr.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, index, Double(max(width, 10))))
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: index, length: min(count, attr.length - index)))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            if draw {
                context.textMatrix = .identity
                context.textPosition = CGPoint(x: x + CGFloat(CTLineGetPenOffsetForFlush(line, flush, Double(width))), y: pageHeight - y - ascent)
                CTLineDraw(line, context)
            }
            y += ascent + descent + leading + 2
            index += count
        }
        return y - top
    }

    private func drawBar(_ blocks: [MDBlock], color: NSColor, baseURL: URL?) {
        let start = cursor
        let x = margin + inset
        inset += 14
        for child in blocks { draw(child, next: nil, baseURL: baseURL) }
        inset -= 14
        strokeBar(x: x, y: start, height: max(8, cursor - start), color: color)
    }

    private func strokeBar(x: CGFloat, y: CGFloat, height: CGFloat, color: NSColor) {
        context.setFillColor(color.cgColor)
        let top = pageHeight - y
        context.fill(CGRect(x: x, y: top - height, width: 3, height: height))
    }

    private func drawList(_ items: [MDListItem], ordered: Bool, start: Int, depth: Int) {
        for (offset, item) in items.enumerated() {
            let marker: String
            if let checked = item.checked {
                marker = checked ? "☑" : "☐"
            } else if ordered {
                marker = "\(start &+ offset)."
            } else {
                marker = "•"
            }
            let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            let prefix = NSAttributedString(string: marker + "  ", attributes: [.font: font, .foregroundColor: theme.ink])
            let body = attributed(item.inlines, size: 12, bold: false)
            let combined = NSMutableAttributedString(attributedString: prefix)
            combined.append(body)
            let inset = CGFloat(depth) * 18
            drawAttributed(combined, width: contentWidth - inset, x: margin + inset, hang: prefix.size().width)
            for child in item.children {
                if case .list(_, let o, let s, let nested) = child {
                    drawList(nested, ordered: o, start: s, depth: depth + 1)
                } else {
                    draw(child, next: nil, baseURL: nil)
                }
            }
        }
    }

    /// A diagram on its tinted block, drawn as the page draws it, as lines and text rather than a picture. One taller
    /// than a page is shrunk onto one.
    private func drawDiagram(_ diagram: MermaidDiagram) {
        let width = contentWidth - inset
        let height = min(MermaidArtist.height(diagram, width: width, scale: 1), pageHeight - margin * 2)
        if height > remaining && cursor > margin { newPage() }
        let rect = CGRect(x: margin + inset, y: pageHeight - cursor - height, width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        theme.diagramFill.setFill()
        SafePath.rounded(rect, radius: 10).fill()
        MermaidArtist.draw(diagram, in: rect.insetBy(dx: 12, dy: 12), theme: theme, scale: 1)
        NSGraphicsContext.restoreGraphicsState()
        cursor += height + 6
    }

    private func drawCode(_ text: String, language: String?) {
        let font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .regular)
        let para = NSMutableParagraphStyle()
        para.lineSpacing = 2
        let attr = NSMutableAttributedString(string: text.isEmpty ? " " : text, attributes: [
            .font: font,
            .foregroundColor: theme.codeInk,
            .paragraphStyle: para
        ])
        if let language, text.utf8.count < 300_000 { PDFExporter.colour(attr, text: text, language: language, theme: theme) }
        let pad: CGFloat = 8
        let size = measure(attr, width: contentWidth - pad * 2)
        ensure(min(size.height + pad * 2, pageHeight - margin * 2))
        var offset = 0
        while offset < max(attr.length, 1) {
            let available = max(20, remaining - pad * 2)
            let chunk = lineChunk(attr, from: offset, width: contentWidth - pad * 2, maxHeight: available)
            let piece = attr.attributedSubstring(from: NSRange(location: offset, length: chunk))
            let pieceSize = measure(piece, width: contentWidth - pad * 2)
            let height = pieceSize.height + pad * 2
            if height > remaining && cursor > margin {
                newPage()
                continue
            }
            let rect = CGRect(x: margin, y: pageHeight - cursor - height, width: contentWidth, height: height)
            context.setFillColor(theme.codeBackground.cgColor)
            context.fill(rect)
            drawAttributed(piece, width: contentWidth - pad * 2, x: margin + pad)
            cursor += pad
            offset += chunk
            if chunk == 0 { break }
        }
    }

    private func lineChunk(_ attr: NSAttributedString, from offset: Int, width: CGFloat, maxHeight: CGFloat) -> Int {
        if offset >= attr.length { return 0 }
        let typesetter = CTTypesetterCreateWithAttributedString(attr)
        var consumed = 0
        var used: CGFloat = 0
        var index = offset
        while index < attr.length {
            let count = CTTypesetterSuggestLineBreak(typesetter, index, Double(width))
            if count <= 0 { break }
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: index, length: count))
            var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
            CTLineGetTypographicBounds(line, &a, &d, &l)
            let h = a + d + l + 1
            if used + h > maxHeight && consumed > 0 { break }
            used += h
            consumed += count
            index += count
            if used > maxHeight { break }
        }
        return max(consumed, index == offset ? min(1, attr.length - offset) : 0)
    }

    private let cellPad: CGFloat = 6

    private func tableFont(_ bold: Bool, _ size: CGFloat) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    }

    /// Column widths and text size. A wide table steps down from 11pt, as far as 8pt, until its words fit.
    /// Then a column whose longest word is too long to keep whole (a URL, say) wraps it, and gives up width
    /// first, so short words elsewhere stay in one piece.
    private func tableLayout(header: [MDCell], rows: [[MDCell]]) -> (cols: [CGFloat], size: CGFloat) {
        let width = max(header.count, rows.map(\.count).max() ?? 0, 1)
        let edge = cellPad * 2 + 2
        func measure(_ size: CGFloat) -> (natural: [CGFloat], word: [CGFloat]) {
            var natural = Array(repeating: CGFloat(28), count: width)
            var word = Array(repeating: CGFloat(0), count: width)
            for (cells, bold) in [(header, true)] + rows.map({ ($0, false) }) {
                let attrs: [NSAttributedString.Key: Any] = [.font: tableFont(bold, size)]
                for index in 0..<width {
                    let text = cells.indices.contains(index) ? cells[index].plain : ""
                    natural[index] = max(natural[index], ceil((text as NSString).size(withAttributes: attrs).width) + edge)
                    let longest = text.split(whereSeparator: \.isWhitespace)
                        .map { (String($0) as NSString).size(withAttributes: attrs).width }.max() ?? 0
                    word[index] = max(word[index], ceil(longest))
                }
            }
            return (natural, word)
        }
        var size: CGFloat = 11
        var widths = measure(size)
        for _ in 0..<3 {
            let floor = zip(widths.natural, widths.word).map { min($0, max(28, min($1, size * 10) + edge)) }.reduce(0, +)
            guard floor > contentWidth, size > 8 else { break }
            size = max(8, size * contentWidth / floor)
            widths = measure(size)
        }
        let cap = size * 9
        var minimum = widths.word.map { max(28, min($0, cap) + edge) }
        let over = zip(widths.natural, minimum).map { min($0, $1) }.reduce(0, +) - contentWidth
        // Narrow the wrapping columns first, down to a few characters wide.
        let wrapping = minimum.indices.filter { widths.word[$0] > cap }
        let give = wrapping.map { minimum[$0] - (size * 4 + edge) }.reduce(0, +)
        if over > 0, give > 0 {
            let share = min(1, over / give)
            for index in wrapping { minimum[index] -= (minimum[index] - (size * 4 + edge)) * share }
        }
        return (HBMetrics.columnWidths(natural: widths.natural, minimum: minimum, available: contentWidth), size)
    }

    private func cellStrings(_ cells: [MDCell], bold: Bool, align: [Align], size: CGFloat, count: Int) -> [NSAttributedString] {
        (0..<count).map { index in
            let para = NSMutableParagraphStyle()
            switch align.indices.contains(index) ? align[index] : .left {
            case .left: para.alignment = .left
            case .center: para.alignment = .center
            case .right: para.alignment = .right
            }
            let text = cells.indices.contains(index) ? cells[index].plain : ""
            return NSAttributedString(string: text, attributes: [.font: tableFont(bold, size), .foregroundColor: theme.ink, .paragraphStyle: para])
        }
    }

    private func rowHeight(_ texts: [NSAttributedString], cols: [CGFloat]) -> CGFloat {
        max(18, texts.enumerated().map { textHeight($1, width: cols[$0] - cellPad * 2) + 8 }.max() ?? 18)
    }

    /// A row taller than this starts wherever there's this much room, and runs on over the next pages.
    private let rowStart: CGFloat = 60

    /// The header and the start of the first row: what has to fit for a table to begin on this page.
    private func tableLead(header: [MDCell], rows: [[MDCell]]) -> CGFloat {
        let layout = tableLayout(header: header, rows: rows)
        let height = { (cells: [MDCell], bold: Bool) in
            self.rowHeight(self.cellStrings(cells, bold: bold, align: [], size: layout.size, count: layout.cols.count), cols: layout.cols)
        }
        return height(header, true) + (rows.first.map { min(height($0, false), rowStart) } ?? 0)
    }

    private func drawTable(align: [Align], header: [MDCell], rows: [[MDCell]]) {
        let (cols, size) = tableLayout(header: header, rows: rows)
        let xs = cols.indices.map { margin + cols[..<$0].reduce(0, +) }
        let tableWidth = cols.reduce(0, +)
        // A row taller than the space left continues on the next page, each cell picking up where it stopped.
        func drawRow(_ cells: [MDCell], headerRow: Bool) {
            var rest = cellStrings(cells, bold: headerRow, align: align, size: size, count: cols.count)
            var height = rowHeight(rest, cols: cols)
            // A row that fits on a page isn't split; a taller one starts here if there's room to.
            if cursor > margin && height > remaining && (height <= pageHeight - margin * 2 || remaining < rowStart) { newPage() }
            while true {
                let slice = min(height, remaining)
                let top = pageHeight - cursor
                if headerRow {
                    context.setFillColor(theme.tableHeader.cgColor)
                    context.fill(CGRect(x: margin, y: top - slice, width: tableWidth, height: slice))
                }
                var drew = false
                for index in rest.indices {
                    let shown = drawText(rest[index], in: CGRect(x: xs[index] + cellPad, y: top - slice + 2, width: cols[index] - cellPad * 2, height: slice - 6))
                    drew = drew || shown > 0
                    rest[index] = rest[index].attributedSubstring(from: NSRange(location: shown, length: rest[index].length - shown))
                }
                // Lines after the text: drawing text leaves the ink color set.
                context.setStrokeColor(theme.tableLine.cgColor)
                context.setLineWidth(0.6)
                context.stroke(CGRect(x: margin, y: top - slice, width: tableWidth, height: slice))
                for x in xs.dropFirst() {
                    context.move(to: CGPoint(x: x, y: top))
                    context.addLine(to: CGPoint(x: x, y: top - slice))
                }
                context.strokePath()
                cursor += slice
                // Done, or stuck on a fresh page (a line taller than the page), which would never end.
                if rest.allSatisfy({ $0.length == 0 }) || (!drew && slice >= pageHeight - margin * 2) { break }
                newPage()
                height = rowHeight(rest, cols: cols)
            }
        }
        if remaining < tableLead(header: header, rows: rows) && cursor > margin { newPage() }
        drawRow(header, headerRow: true)
        for row in rows {
            drawRow(row, headerRow: false)
        }
    }

    func drawCSV(_ rows: [[String]]) {
        guard !rows.isEmpty else { return }
        let cells = rows.map { $0.map { MDCell(inlines: [.text($0)]) } }
        drawTable(align: Array(repeating: .left, count: rows[0].count), header: cells[0], rows: Array(cells.dropFirst()))
    }

    /// What a picture that can't be read says: in Quick Look, that it isn't available there (its sandbox may keep it
    /// from the files beside the one it shows: the owner's README had empty frames), then its alt text; elsewhere its
    /// alt text, or its address.
    private func standInText(alt: String, source: String) -> NSAttributedString {
        let centred = NSMutableParagraphStyle()
        centred.alignment = quickLook ? .center : .natural
        let text = quickLook ? "Not available in Quick Look" + (alt.isEmpty ? "" : "\n" + alt) : (alt.isEmpty ? source : alt)
        return NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: quickLook ? 10 : 11), .foregroundColor: theme.muted, .paragraphStyle: centred])
    }

    /// In Quick Look a box as big as the HTML asks, or a modest one; elsewhere just the text, measured as `drawText`
    /// draws it (measured another way, the line didn't fit and nothing was drawn).
    private func standInSize(_ picture: HTMLPicture, width: CGFloat) -> CGSize {
        let note = standInText(alt: picture.alt, source: picture.source)
        guard quickLook else {
            let line = min(width, ceil(measure(note, width: width).width) + 4)
            return CGSize(width: line, height: textHeight(note, width: line))
        }
        let box = HTMLDrawing.size(of: picture, natural: CGSize(width: min(240, width), height: 72), within: width)
        return CGSize(width: max(box.width, 64), height: max(box.height, textHeight(note, width: max(box.width, 64) - 12) + 12))
    }

    private func drawStandIn(alt: String, source: String, in rect: CGRect) {
        let note = standInText(alt: alt, source: source)
        guard quickLook else { _ = drawText(note, in: rect); return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        theme.codeBackground.setFill()
        theme.rule.setStroke()
        let box = SafePath.rounded(rect.insetBy(dx: 0.5, dy: 0.5), radius: 6)
        box.fill()
        box.stroke()
        NSGraphicsContext.restoreGraphicsState()
        let inner = rect.insetBy(dx: 6, dy: 6)
        let height = min(inner.height, textHeight(note, width: inner.width))
        _ = drawText(note, in: CGRect(x: inner.minX, y: inner.midY - height / 2, width: inner.width, height: height))
    }

    private func drawImage(url: String, alt: String, baseURL: URL?) {
        if let image = loadImage(url: url, baseURL: baseURL) {
            drawImage(image, maxWidth: contentWidth)
            return
        }
        if quickLook {
            let size = standInSize(HTMLPicture(source: url, alt: alt), width: contentWidth - inset)
            if size.height > remaining && cursor > margin { newPage() }
            drawStandIn(alt: alt, source: url, in: CGRect(x: margin + inset, y: pageHeight - cursor - size.height, width: size.width, height: size.height))
            cursor += size.height + 4
            return
        }
        let attr = NSAttributedString(string: alt.isEmpty ? url : alt, attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: theme.muted
        ])
        drawAttributed(attr, width: contentWidth)
    }

    private func loadImage(url: String, baseURL: URL?) -> NSImage? {
        if url.hasPrefix("http://") || url.hasPrefix("https://") { return nil }
        // A link's spaces and brackets are percent-encoded; the file's name isn't.
        let file = URL(fileURLWithPath: url.removingPercentEncoding ?? url, relativeTo: baseURL).standardizedFileURL
        return NSImage(contentsOf: file)
    }

    private func drawImage(_ image: NSImage, maxWidth: CGFloat) {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }
        let scale = min(1, maxWidth / size.width)
        let w = size.width * scale
        let h = size.height * scale
        if h > remaining && cursor > margin { newPage() }
        let rect = CGRect(x: margin, y: pageHeight - cursor - h, width: w, height: h)
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            context.draw(cg, in: rect)
        }
        cursor += h + 4
    }

    /// Draws text line by line from the cursor. Lines after the first sit `hang` further in, as a list
    /// item's do under its text.
    func drawAttributed(_ attr: NSAttributedString, width: CGFloat, x: CGFloat? = nil, hang: CGFloat = 0) {
        let originX = (x ?? margin) + inset
        let width = width - inset
        guard attr.length > 0 else { cursor += 4; return }
        let typesetter = CTTypesetterCreateWithAttributedString(attr)
        var index = 0
        while index < attr.length {
            let indent = index == 0 ? 0 : hang
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, index, Double(width - indent)))
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: index, length: min(count, attr.length - index)))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            let height = ascent + descent + leading + 2
            if height > remaining && cursor > margin {
                newPage()
            }
            let baseline = pageHeight - cursor - ascent
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: originX + indent, y: baseline)
            CTLineDraw(line, context)
            cursor += height
            index += count
            if count == 0 { break }
        }
    }


    /// Draws as much of `attr` as fits in `rect`, from the top, and returns how many characters that was.
    private func drawText(_ attr: NSAttributedString, in rect: CGRect) -> Int {
        guard attr.length > 0, rect.height > 0 else { return 0 }
        let framesetter = CTFramesetterCreateWithAttributedString(attr)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), CGPath(rect: rect, transform: nil), nil)
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
        return CTFrameGetVisibleStringRange(frame).length
    }

    /// Height `drawText` needs for all of `attr` at `width`, measured the same way it draws.
    private func textHeight(_ attr: NSAttributedString, width: CGFloat) -> CGFloat {
        guard attr.length > 0 else { return 0 }
        let framesetter = CTFramesetterCreateWithAttributedString(attr)
        let size = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRange(location: 0, length: 0), nil, CGSize(width: width, height: .greatestFiniteMagnitude), nil)
        return ceil(size.height) + 1
    }

    private func measure(_ attr: NSAttributedString, width: CGFloat? = nil) -> CGSize {
        let w = width ?? contentWidth
        let bounds = attr.boundingRect(
            with: NSSize(width: w, height: 10_000),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        return CGSize(width: ceil(bounds.width), height: ceil(bounds.height))
    }

    private func attributed(_ inlines: [MDInline], size: CGFloat, bold: Bool) -> NSAttributedString {
        let result = NSMutableAttributedString()
        func font(bold: Bool, italic: Bool, mono: Bool) -> NSFont {
            if mono { return NSFont.monospacedSystemFont(ofSize: size * 0.92, weight: .regular) }
            var base = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            if italic { base = NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask) }
            return base
        }
        // The HTML tags open in the sentence: what they do is added to what the Markdown around them does.
        var tags = InlineTagState()
        func append(_ inlines: [MDInline], bold: Bool, italic: Bool, strike: Bool, link: String?) {
            for inline in inlines {
                switch inline {
                case .text(let text), .code(let text), .verbatim(let text):
                    let mono = if case .code = inline { true } else { tags.code || tags.key }
                    let link = link ?? tags.link
                    var face = font(bold: bold || tags.bold, italic: italic || tags.italic, mono: mono)
                    if tags.script != 0 { face = NSFontManager.shared.convert(face, toSize: face.pointSize * 0.75) }
                    var attrs: [NSAttributedString.Key: Any] = [
                        .font: face,
                        .foregroundColor: link == nil ? (mono ? theme.codeInk : theme.ink) : theme.link
                    ]
                    if strike || tags.strike { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                    if tags.underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                    if tags.script != 0 { attrs[.baselineOffset] = size * (tags.script > 0 ? 0.35 : -0.15) }
                    if mono { attrs[.backgroundColor] = theme.codeBackground }
                    if let link { attrs[.link] = link }
                    result.append(NSAttributedString(string: text, attributes: attrs))
                case .html(let raw):
                    if MarkdownComments.isMarker(raw) { continue }
                    guard let tag = InlineTag(raw) else {
                        append([.text(raw)], bold: bold, italic: italic, strike: strike, link: link)
                        continue
                    }
                    switch tags.take(tag) {
                    case .none: break
                    case .lineBreak: append([.hardBreak], bold: bold, italic: italic, strike: strike, link: link)
                    case .picture(let picture): append([.text(picture.alt)], bold: bold, italic: italic, strike: strike, link: link)
                    }
                case .softBreak, .hardBreak:
                    result.append(NSAttributedString(string: "\n", attributes: [.font: font(bold: bold, italic: italic, mono: false)]))
                case .emphasis(let inner):
                    append(inner, bold: bold, italic: true, strike: strike, link: link)
                case .strong(let inner):
                    append(inner, bold: true, italic: italic, strike: strike, link: link)
                case .strike(let inner):
                    append(inner, bold: bold, italic: italic, strike: true, link: link)
                case .link(let text, let url), .reference(let text, _, let url, _):
                    append(text, bold: bold, italic: italic, strike: strike, link: url)
                case .wiki(let wiki):
                    append([.text(wiki.words)], bold: bold, italic: italic, strike: strike, link: nil)
                case .definition(let raw):
                    // As the page shows it: the line as written, in the quiet colour.
                    result.append(NSAttributedString(string: raw, attributes: [.font: font(bold: false, italic: false, mono: false), .foregroundColor: theme.muted]))
                case .image(let alt, _):
                    append([.text(MarkdownComments.strippingComments(from: alt))], bold: bold, italic: italic, strike: strike, link: link)
                case .footnote(let label, _):
                    // Its label raised and small, as the page draws it.
                    result.append(NSAttributedString(string: label, attributes: [
                        .font: NSFont.systemFont(ofSize: size * 0.72, weight: .medium),
                        .foregroundColor: theme.link,
                        .baselineOffset: size * 0.35
                    ]))
                case .math(let latex):
                    let image = MathRenderer.image(latex: latex, fontSize: size, color: theme.ink, display: false)
                    let attachment = NSTextAttachment()
                    attachment.image = image
                    attachment.bounds = CGRect(x: 0, y: -image.alignmentRect.minY, width: image.size.width, height: image.size.height)
                    result.append(NSAttributedString(attachment: attachment))
                }
            }
        }
        append(inlines, bold: bold, italic: false, strike: false, link: nil)
        if result.length == 0 {
            result.append(NSAttributedString(string: " ", attributes: [.font: NSFont.systemFont(ofSize: size)]))
        }
        return result
    }
}
#endif
