import Foundation
#if canImport(AppKit)
import AppKit

enum SafePath {
    static func rounded(_ rect: NSRect, radius: CGFloat) -> NSBezierPath {
        guard rect.width > 2, rect.height > 2, rect.origin.x.isFinite, rect.origin.y.isFinite else {
            return NSBezierPath()
        }
        let limit = min(rect.width, rect.height) / 2 - 0.5
        let used = min(max(0, radius), max(0, limit))
        return NSBezierPath(roundedRect: rect, xRadius: used, yRadius: used)
    }
}

/// Draws diagrams for the page and the PDF (Quick Look): the same artist, so they match.
enum MermaidArtist {
    /// What VoiceOver reads for a diagram: its kind, then who connects to whom.
    static func describe(_ diagram: MermaidDiagram) -> String {
        guard diagram.kind.drawable else { return "Can't draw this diagram: \(kindName(diagram)). Its source: \(diagram.source)" }
        switch diagram.kind {
        case .flow(_, let nodes, let edges):
            let label = Dictionary(nodes.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
            let links = edges.map { "\(label[$0.from] ?? $0.from) to \(label[$0.to] ?? $0.to)" }
            return (["Flowchart"] + links).joined(separator: ". ")
        case .sequence(_, let messages):
            return (["Sequence diagram"] + messages.map { "\($0.from) to \($0.to): \($0.text)" }).joined(separator: ". ")
        case .pie(let title, let slices):
            return ([title ?? "Pie chart"] + slices.map { "\($0.label) \($0.value.formatted())" }).joined(separator: ". ")
        case .unsupported:
            return ""
        }
    }

    /// The diagram's first word as written ("gantt", "flowchart"), for saying what couldn't be drawn.
    private static func kindName(_ diagram: MermaidDiagram) -> String {
        diagram.source.split(whereSeparator: \.isNewline).lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("%%") }?.split(separator: " ").first.map(String.init) ?? "empty"
    }

    /// What's shown for a diagram Hashbrown can't draw: a line saying so, then all of its source, wrapped. (A gantt
    /// showed five lines of its source and broken syntax an empty box.)
    private static func fallback(_ diagram: MermaidDiagram, theme: HBTheme, scale: CGFloat) -> NSAttributedString {
        let text = NSMutableAttributedString(string: "Can't draw this diagram (\(kindName(diagram))). Its source:\n", attributes: [
            .font: NSFont.systemFont(ofSize: 12 * scale, weight: .semibold), .foregroundColor: theme.diagramInk
        ])
        text.append(NSAttributedString(string: diagram.source.trimmingCharacters(in: .newlines), attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 11 * scale, weight: .regular), .foregroundColor: theme.diagramInk
        ]))
        return text
    }

    /// Measured as `draw(in:)` lays it out: without the font's leading, which came out a line short of what's drawn.
    private static func fallbackHeight(_ diagram: MermaidDiagram, width: CGFloat, scale: CGFloat) -> CGFloat {
        ceil(fallback(diagram, theme: .paper, scale: scale).boundingRect(with: NSSize(width: max(width, 40), height: .greatestFiniteMagnitude),
                                                                          options: [.usesLineFragmentOrigin]).height)
    }

    static func height(_ diagram: MermaidDiagram, width: CGFloat, scale: CGFloat) -> CGFloat {
        // Every kind's own height, inside the block's 12-point padding.
        guard diagram.kind.drawable else { return fallbackHeight(diagram, width: width - 24, scale: scale) + 24 }
        switch diagram.kind {
        case .flow(let direction, let nodes, let edges):
            // As laid out, shrunk to the block's width as it's drawn.
            let size = flowLayout(direction: direction, nodes: nodes, edges: edges, scale: scale).size
            let fit = size.width > 0 ? min(1, (width - 24) / size.width) : 1
            return max(size.height * fit, 24 * scale) + 24
        case .sequence(_, let messages):
            return (CGFloat(max(messages.count, 1)) * 42 + 70) * scale
        case .pie(let title, let slices):
            return ((title == nil ? 0 : 24) + max(196, CGFloat(slices.count) * 20 + 8)) * scale + 24
        case .unsupported:
            return 0
        }
    }

    /// The words a diagram shows, for search. `draw` numbers its labels in this order.
    static func labels(_ diagram: MermaidDiagram) -> [String] {
        guard diagram.kind.drawable else { return [diagram.source] }
        switch diagram.kind {
        case .flow(_, let nodes, let edges): return nodes.map(\.label) + edges.compactMap(\.label)
        case .sequence(let actors, let messages): return actors + messages.map(\.text)
        case .pie: return []
        case .unsupported: return [diagram.source]
        }
    }

    /// `highlight` gives the find color for a label, by its index in `labels`, when it holds a match.
    static func draw(_ diagram: MermaidDiagram, in rect: NSRect, theme: HBTheme, scale: CGFloat, highlight: (Int) -> NSColor? = { _ in nil }) {
        guard diagram.kind.drawable else {
            fallback(diagram, theme: theme, scale: scale).draw(in: rect)
            return
        }
        switch diagram.kind {
        case .flow(let direction, let nodes, let edges):
            drawFlow(direction: direction, nodes: nodes, edges: edges, in: rect, theme: theme, scale: scale, highlight: highlight)
        case .sequence(let actors, let messages):
            drawSequence(actors: actors, messages: messages, in: rect, theme: theme, scale: scale, highlight: highlight)
        case .pie(let title, let slices):
            drawPie(title: title, slices: slices, in: rect, theme: theme, scale: scale)
        case .unsupported:
            break
        }
    }

    /// A label with the find color behind it when it holds a match.
    private static func drawLabel(_ text: String, index: Int, font: NSFont, at point: NSPoint, theme: HBTheme, highlight: (Int) -> NSColor?) {
        let found = highlight(index)
        let label = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: found == nil ? theme.diagramInk : theme.findInk])
        if let found {
            found.setFill()
            SafePath.rounded(NSRect(origin: point, size: label.size()).insetBy(dx: -3, dy: -1), radius: 3).fill()
        }
        label.draw(at: point)
    }

    /// A flowchart laid out at `scale`, its labels measured as they're drawn.
    static func flowLayout(direction: MermaidDiagram.Direction, nodes: [MermaidDiagram.Node], edges: [MermaidDiagram.Edge], scale: CGFloat) -> MermaidLayout {
        MermaidLayout(direction: direction, nodes: nodes, edges: edges, scale: scale) { text, width, edge in
            let size = flowLabel(text, edge: edge, scale: scale).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                                                              options: [.usesLineFragmentOrigin, .usesFontLeading]).size
            return CGSize(width: ceil(size.width), height: ceil(size.height))
        }
    }

    private static func flowLabel(_ text: String, edge: Bool, scale: CGFloat, color: NSColor = .black) -> NSAttributedString {
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        let font = edge ? NSFont.systemFont(ofSize: 10 * scale) : NSFont.systemFont(ofSize: 12 * scale, weight: .medium)
        return NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: centred])
    }

    /// Where a layout's top-left corner goes in `rect` (y up), and how much it's shrunk to fit: centred, never enlarged.
    /// shortcut: a chart far wider than the page shrinks with its text; scroll it sideways if that reads badly.
    static func placement(of layout: MermaidLayout, in rect: NSRect) -> (origin: NSPoint, fit: CGFloat) {
        let size = layout.size
        let fit = min(1, size.width > 0 ? rect.width / size.width : 1, size.height > 0 ? rect.height / size.height : 1)
        return (NSPoint(x: rect.midX - size.width * fit / 2, y: rect.midY + size.height * fit / 2), fit)
    }

    /// Where each node of a flowchart is drawn in `rect`.
    static func flowFrames(direction: MermaidDiagram.Direction, nodes: [MermaidDiagram.Node], edges: [MermaidDiagram.Edge], in rect: NSRect, scale: CGFloat) -> [String: NSRect] {
        let layout = flowLayout(direction: direction, nodes: nodes, edges: edges, scale: scale)
        let (origin, fit) = placement(of: layout, in: rect)
        return layout.frames.mapValues { NSRect(x: origin.x + $0.minX * fit, y: origin.y - $0.maxY * fit, width: $0.width * fit, height: $0.height * fit) }
    }

    private static func drawFlow(direction: MermaidDiagram.Direction, nodes: [MermaidDiagram.Node], edges: [MermaidDiagram.Edge], in rect: NSRect, theme: HBTheme, scale: CGFloat, highlight: (Int) -> NSColor?) {
        let layout = flowLayout(direction: direction, nodes: nodes, edges: edges, scale: scale)
        let (origin, fit) = placement(of: layout, in: rect)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let place = NSAffineTransform()
        place.translateX(by: origin.x, yBy: origin.y)
        place.scale(by: fit)
        place.concat()
        // The layout's y runs down from its top; the page's runs up.
        func up(_ point: CGPoint) -> NSPoint { NSPoint(x: point.x, y: -point.y) }
        func up(_ frame: CGRect) -> NSRect { NSRect(x: frame.minX, y: -frame.maxY, width: frame.width, height: frame.height) }

        // Edges first: labels and nodes go over them, so a line passing behind a label doesn't strike it through.
        theme.accent.setStroke()
        theme.accent.setFill()
        for (edge, route) in zip(edges, layout.routes) where route.points.count > 1 {
            let path = NSBezierPath()
            path.move(to: up(route.points[0]))
            route.points.dropFirst().forEach { path.line(to: up($0)) }
            if edge.dashed { path.setLineDash([4 * scale, 3 * scale], count: 2, phase: 0) }
            path.lineWidth = 1.4
            path.lineJoinStyle = .round
            path.stroke()
            if edge.arrow { arrowhead(from: up(route.points[route.points.count - 2]), to: up(route.points[route.points.count - 1]), size: 8 * scale) }
        }
        for (index, node) in nodes.enumerated() {
            guard let frame = layout.frames[node.id].map(up) else { continue }
            let found = highlight(index)
            (found ?? theme.diagramNode).setFill()
            theme.diagramStroke.setStroke()
            let path: NSBezierPath
            switch node.shape {
            case .circle: path = NSBezierPath(ovalIn: frame)
            case .diamond:
                path = NSBezierPath()
                path.move(to: NSPoint(x: frame.midX, y: frame.maxY))
                path.line(to: NSPoint(x: frame.maxX, y: frame.midY))
                path.line(to: NSPoint(x: frame.midX, y: frame.minY))
                path.line(to: NSPoint(x: frame.minX, y: frame.midY))
                path.close()
            case .round, .stadium:
                path = SafePath.rounded(frame, radius: min(16 * scale, frame.height / 2))
            case .rect:
                path = SafePath.rounded(frame, radius: 6 * scale)
            }
            path.fill()
            path.lineWidth = 1
            path.stroke()
            drawWrapped(flowLabel(node.label, edge: false, scale: scale, color: found == nil ? theme.diagramInk : theme.findInk),
                        width: 156 * scale, centredIn: frame)
        }
        // Edge labels follow the node labels in `labels`, counted whether or not the edge can be drawn.
        var nextLabel = nodes.count
        for (edge, route) in zip(edges, layout.routes) {
            guard let text = edge.label else { continue }
            let found = highlight(nextLabel)
            nextLabel += 1
            guard let box = route.label.map(up) else { continue }
            (found ?? theme.diagramFill).setFill()
            SafePath.rounded(box, radius: 3 * scale).fill()
            drawWrapped(flowLabel(text, edge: true, scale: scale, color: found == nil ? theme.diagramInk : theme.findInk), width: box.width, centredIn: box)
        }
    }

    /// Text wrapped at `width`, centred in `frame`.
    private static func drawWrapped(_ text: NSAttributedString, width: CGFloat, centredIn frame: NSRect) {
        let size = text.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        text.draw(with: NSRect(x: frame.midX - width / 2, y: frame.midY - ceil(size.height) / 2, width: width, height: ceil(size.height)),
                  options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    private static func drawSequence(actors: [String], messages: [MermaidDiagram.Message], in rect: NSRect, theme: HBTheme, scale: CGFloat, highlight: (Int) -> NSColor?) {
        let count = max(actors.count, 1)
        let gap = rect.width / CGFloat(count)
        var xOf: [String: CGFloat] = [:]
        for (index, actor) in actors.enumerated() {
            let x = rect.minX + gap * (CGFloat(index) + 0.5)
            xOf[actor] = x
            let box = NSRect(x: x - 46 * scale, y: rect.maxY - 32 * scale, width: 92 * scale, height: 26 * scale)
            let found = highlight(index)
            (found ?? theme.diagramNode).setFill()
            SafePath.rounded(box, radius: 6 * scale).fill()
            let label = NSAttributedString(string: actor, attributes: [.font: NSFont.systemFont(ofSize: 11 * scale, weight: .semibold), .foregroundColor: found == nil ? theme.diagramInk : theme.findInk])
            label.draw(at: NSPoint(x: box.midX - label.size().width / 2, y: box.midY - label.size().height / 2))
            theme.rule.setStroke()
            let line = NSBezierPath()
            line.move(to: NSPoint(x: x, y: rect.maxY - 34 * scale))
            line.line(to: NSPoint(x: x, y: rect.minY + 8))
            line.stroke()
        }
        for (index, message) in messages.enumerated() {
            guard let a = xOf[message.from], let b = xOf[message.to] else { continue }
            let y = rect.maxY - (56 + CGFloat(index) * 36) * scale
            theme.accent.setStroke()
            let path = NSBezierPath()
            path.move(to: NSPoint(x: a, y: y))
            path.line(to: NSPoint(x: b, y: y))
            if message.dashed { path.setLineDash([3 * scale, 3 * scale], count: 2, phase: 0) }
            path.stroke()
            if message.arrow {
                theme.accent.setFill()
                arrowhead(from: NSPoint(x: a, y: y), to: NSPoint(x: b, y: y), size: 8 * scale)
            }
            drawLabel(message.text, index: actors.count + index, font: NSFont.systemFont(ofSize: 11 * scale), at: NSPoint(x: min(a, b) + 8, y: y + 4 * scale), theme: theme, highlight: highlight)
        }
    }

    /// A filled head at `end`, pointing along the line from `start`. Edges had none, so a flow read either way.
    static func arrowhead(from start: NSPoint, to end: NSPoint, size: CGFloat) {
        let angle = atan2(end.y - start.y, end.x - start.x)
        let path = NSBezierPath()
        path.move(to: end)
        path.line(to: NSPoint(x: end.x - size * cos(angle - .pi / 7), y: end.y - size * sin(angle - .pi / 7)))
        path.line(to: NSPoint(x: end.x - size * cos(angle + .pi / 7), y: end.y - size * sin(angle + .pi / 7)))
        path.close()
        path.fill()
    }

    /// A colour of its own for each of `count` slices: hues evenly round the wheel from the theme's accent, saturated and
    /// bright enough to tell apart. (The theme's five callout colours repeated, and some themes share some of them.)
    static func sliceColors(_ count: Int, theme: HBTheme) -> [NSColor] {
        let accent = theme.accent.usingColorSpace(.deviceRGB) ?? theme.accent
        var (hue, saturation, brightness, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        accent.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return (0..<count).map { index in
            NSColor(deviceHue: (hue + CGFloat(index) / CGFloat(count)).truncatingRemainder(dividingBy: 1),
                    saturation: max(saturation, 0.45), brightness: min(max(brightness, 0.6), 0.9), alpha: 1)
        }
    }

    /// The title over the pie, and beside it a legend: each slice's colour, label, value and share.
    private static func drawPie(title: String?, slices: [MermaidDiagram.Slice], in rect: NSRect, theme: HBTheme, scale: CGFloat) {
        var area = rect
        if let title {
            let text = NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 13 * scale, weight: .semibold), .foregroundColor: theme.diagramInk])
            text.draw(with: NSRect(x: rect.minX + 4 * scale, y: rect.maxY - 20 * scale, width: rect.width - 8 * scale, height: 20 * scale), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            area.size.height -= 24 * scale
        }
        let total = max(slices.reduce(0) { $0 + max($1.value, 0) }, 0.001)
        let side = min(area.height - 8 * scale, area.width * 0.45)
        guard side > 4 else { return }
        let box = NSRect(x: area.minX + 4 * scale, y: area.midY - side / 2, width: side, height: side)
        let colors = sliceColors(slices.count, theme: theme)
        var angle: CGFloat = 90
        for (index, slice) in slices.enumerated() {
            let sweep = CGFloat(max(slice.value, 0) / total) * 360
            let path = NSBezierPath()
            path.move(to: NSPoint(x: box.midX, y: box.midY))
            path.appendArc(withCenter: NSPoint(x: box.midX, y: box.midY), radius: side / 2, startAngle: angle, endAngle: angle - sweep, clockwise: true)
            path.close()
            colors[index].setFill()
            path.fill()
            angle -= sweep
        }
        let row = 20 * scale
        let x = box.maxX + 20 * scale
        var y = area.midY + CGFloat(slices.count) * row / 2 - row
        for (index, slice) in slices.enumerated() {
            colors[index].setFill()
            SafePath.rounded(NSRect(x: x, y: y + 5 * scale, width: 10 * scale, height: 10 * scale), radius: 2 * scale).fill()
            let share = Int((max(slice.value, 0) / total * 100).rounded())
            let text = NSAttributedString(string: "\(slice.label)   \(slice.value.formatted()) · \(share)%", attributes: [
                .font: NSFont.systemFont(ofSize: 11 * scale), .foregroundColor: theme.diagramInk
            ])
            text.draw(with: NSRect(x: x + 16 * scale, y: y + 3 * scale, width: max(area.maxX - x - 16 * scale, 0), height: 15 * scale),
                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            y -= row
        }
    }
}
#endif
