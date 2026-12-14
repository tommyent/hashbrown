#if canImport(AppKit)
import AppKit

/// The parts of drawing HTML that the page and the PDF exporter share: how its text is styled, how big a
/// picture is, and how a row of pictures is set out.
public enum HTMLDrawing {
    /// A line of HTML text as styled text. `size` is the body size; headings pass theirs with `bold`.
    public static func attributed(_ runs: [HTMLRun], size: CGFloat, bold: Bool, theme: HBTheme, align: Align? = nil,
                                  ink: NSColor? = nil, face: ((CGFloat, Bool, Bool, Bool) -> NSFont)? = nil) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for run in runs {
            let mono = run.code || run.key
            let points = size * (mono ? 0.9 : run.script == 0 ? 1 : 0.75)
            let font: NSFont
            if let face {
                font = face(points, bold || run.bold, run.italic, mono)
            } else if mono {
                font = .monospacedSystemFont(ofSize: points, weight: .regular)
            } else {
                let system = NSFont.systemFont(ofSize: points, weight: bold || run.bold ? .semibold : .regular)
                font = run.italic ? NSFontManager.shared.convert(system, toHaveTrait: .italicFontMask) : system
            }
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: run.link == nil ? (mono ? theme.codeInk : ink ?? theme.ink) : theme.link
            ]
            if run.strike { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if mono { attributes[.backgroundColor] = theme.codeBackground }
            if run.script != 0 { attributes[.baselineOffset] = CGFloat(run.script) * size * (run.script > 0 ? 0.35 : 0.15) }
            if let link = run.link { attributes[.link] = link }
            result.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        if let align, align != .left {
            let style = NSMutableParagraphStyle()
            style.alignment = align == .center ? .center : .right
            result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: result.length))
        }
        return result
    }

    /// How big a picture is drawn in a space `width` wide: as its `width` and `height` say, else its own
    /// size, and never wider than the space. `natural` is the picture's own size, or its alt text's.
    public static func size(of picture: HTMLPicture, natural: CGSize, within width: CGFloat) -> CGSize {
        guard natural.width > 0, natural.height > 0 else { return .zero }
        var wide = natural.width
        switch (picture.width, picture.height) {
        case (.points(let points)?, _): wide = points
        case (.percent(let percent)?, _): wide = width * percent / 100
        case (nil, .points(let points)?): wide = natural.width * points / natural.height
        default: break
        }
        wide = min(max(wide, 1), max(width, 1))
        return CGSize(width: wide, height: (natural.height * wide / natural.width).rounded(.up))
    }

    /// Pictures side by side, wrapping onto new lines, each line set left, centered or right in `width`.
    /// Returns each picture's frame, top-left based, and the height of them all.
    public static func rows(_ sizes: [CGSize], width: CGFloat, align: Align?, gap: CGFloat = 8) -> (frames: [CGRect], height: CGFloat) {
        var frames: [CGRect] = []
        var top: CGFloat = 0
        var line: [CGSize] = []
        func place() {
            guard !line.isEmpty else { return }
            let used = line.map(\.width).reduce(0, +) + gap * CGFloat(line.count - 1)
            let tall = line.map(\.height).max() ?? 0
            var x: CGFloat = align == .center ? (width - used) / 2 : align == .right ? width - used : 0
            x = max(0, x)
            for size in line {
                frames.append(CGRect(x: x, y: top + tall - size.height, width: size.width, height: size.height))
                x += size.width + gap
            }
            top += tall + gap
            line = []
        }
        for size in sizes {
            let used = line.map(\.width).reduce(0, +) + gap * CGFloat(line.count)
            if !line.isEmpty, used + size.width > width + 0.5 { place() }
            line.append(size)
        }
        place()
        return (frames, max(0, top - gap))
    }

    /// The width of each column of an HTML table `width` wide: what the first cells that say ask for, and an
    /// equal share of the rest for the others.
    public static func columns(_ rows: [[HTMLCell]], width: CGFloat) -> [CGFloat] {
        let count = rows.map { $0.map(\.span).reduce(0, +) }.max() ?? 0
        guard count > 0 else { return [] }
        var asked = [CGFloat?](repeating: nil, count: count)
        for row in rows {
            var column = 0
            for cell in row {
                if cell.span == 1, column < count, asked[column] == nil {
                    switch cell.width {
                    case .points(let points)?: asked[column] = points
                    case .percent(let percent)?: asked[column] = width * percent / 100
                    case nil: break
                    }
                }
                column += cell.span
            }
        }
        let fixed = asked.compactMap { $0 }.reduce(0, +)
        let open = asked.filter { $0 == nil }.count
        let share = open > 0 ? max(40, (width - fixed) / CGFloat(open)) : 0
        var columns = asked.map { $0 ?? share }
        // Asked for more than there is, or less: the columns keep their proportions and fill the table.
        let total = columns.reduce(0, +)
        if total > 0, abs(total - width) > 0.5 { columns = columns.map { $0 * width / total } }
        return columns
    }
}
#endif
