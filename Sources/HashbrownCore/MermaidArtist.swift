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
        case .flow(_, let nodes, let edges), .state(_, let nodes, let edges), .classes(_, let nodes, let edges):
            var words = [String]()
            switch diagram.kind {
            case .state: words.append("State diagram")
            case .classes: words.append("Class diagram")
            default: words.append("Flowchart")
            }
            let names = nodes.map { node in
                node.shape == .initial ? "Start" : node.shape == .final ? "End" : node.label
            }
            if edges.isEmpty || nodes.first?.shape == .classBox { words += names }
            let label = Dictionary(zip(nodes.map(\.id), names), uniquingKeysWith: { first, _ in first })
            for edge in edges {
                let a = label[edge.from]?.components(separatedBy: "\n").first ?? edge.from
                let b = label[edge.to]?.components(separatedBy: "\n").first ?? edge.to
                let (tip, other) = edge.markerAtStart ? (a, b) : (b, a)
                let phrase: String
                switch edge.marker {
                case .composition: phrase = "\(tip) contains \(other)"
                case .aggregation: phrase = "\(tip) groups \(other)"
                case .inheritance: phrase = edge.dashed ? "\(other) implements \(tip)" : "\(other) inherits from \(tip)"
                case .association: phrase = edge.dashed ? "\(other) depends on \(tip)" : "\(other) to \(tip)"
                case nil: phrase = "\(a) to \(b)"
                }
                words.append(phrase + (edge.label.map { ": " + $0 } ?? ""))
            }
            return words.joined(separator: ". ")
        case .sequence(_, let messages):
            return (["Sequence diagram"] + messages.map { message -> String in
                switch message.event {
                case .group, .branch: return message.text
                case .end: return "End"
                case .activate: return "Activate \(message.from)"
                case .deactivate: return "Deactivate \(message.from)"
                case .exchange: return "\(message.from) and \(message.to) exchange: \(message.text)"
                case .note(let side):
                    let span = message.from == message.to ? message.from : "\(message.from) and \(message.to)"
                    return "Note \(side) \(span): \(message.text)"
                default: return "\(message.from) to \(message.to): \(message.text)"
                }
            }).joined(separator: ". ")
        case .gantt(let title, let tasks):
            var words = ["Gantt chart"]
            if let title { words.append(title) }
            for task in tasks {
                if let section = task.section { words.append(section) }
                let tags = task.tags.isEmpty ? "" : ", " + task.tags.joined(separator: ", ")
                words.append("\(task.label)\(tags), \(MermaidDiagram.ScheduledTask.date(task.start)) to \(MermaidDiagram.ScheduledTask.date(task.end))")
            }
            return words.joined(separator: ". ")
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
        case .flow(let direction, let nodes, let edges), .state(let direction, let nodes, let edges), .classes(let direction, let nodes, let edges):
            // As laid out, shrunk to the block's width as it's drawn.
            let size = flowLayout(direction: direction, nodes: nodes, edges: edges, scale: scale).size
            let fit = size.width > 0 ? min(1, (width - 24) / size.width) : 1
            return max(size.height * fit, 24 * scale) + 24
        case .sequence(let actors, let messages):
            let fit = max(0, width - 24) / max(320, CGFloat(actors.count) * 126)
            return sequenceHeight(messages) * min(fit, scale) + 24
        case .gantt(let title, let tasks):
            return scheduleHeight(title, tasks) * min(max(0, width - 24) / 400, scale) + 24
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
        case .flow(_, let nodes, let edges), .state(_, let nodes, let edges), .classes(_, let nodes, let edges):
            return nodes.map(\.label) + edges.compactMap(\.label)
        case .gantt(let title, let tasks): return MermaidDiagram.scheduleLabels(title, tasks)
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
        case .flow(let direction, let nodes, let edges), .state(let direction, let nodes, let edges), .classes(let direction, let nodes, let edges):
            drawFlow(direction: direction, nodes: nodes, edges: edges, in: rect, theme: theme, scale: scale, highlight: highlight)
        case .gantt(let title, let tasks):
            drawSchedule(title, tasks, in: rect, theme: theme, scale: scale, highlight: highlight)
        case .sequence(let actors, let messages):
            drawSequence(actors: actors, messages: messages, in: rect, theme: theme, scale: scale, highlight: highlight)
        case .pie(let title, let slices):
            drawPie(title: title, slices: slices, in: rect, theme: theme, scale: scale)
        case .unsupported:
            break
        }
    }

    /// A single row, bounded by its lane even for very long labels.
    static func rowLabel(_ text: String, in box: NSRect, theme: HBTheme, found: NSColor? = nil,
                         bold: Bool = false, centered: Bool = false) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = centered ? .center : .left
        let font = NSFont.systemFont(ofSize: bold ? 12 : 11, weight: bold ? .semibold : .regular)
        let label = NSAttributedString(string: text, attributes: [.font: font, .paragraphStyle: style,
                                                                  .foregroundColor: found == nil ? theme.diagramInk : theme.findInk])
        if let found {
            found.setFill()
            SafePath.rounded(box, radius: 3).fill()
        }
        let height = ceil(label.size().height)
        label.draw(in: NSRect(x: box.minX + 3, y: box.midY - height / 2, width: max(1, box.width - 6), height: height))
    }

    /// Fit a row-based diagram to a narrow window or a single PDF page.
    static func drawRows(in rect: NSRect, scale: CGFloat, height: CGFloat, minWidth: CGFloat, draw: (NSRect) -> Void) {
        let fit = min(scale, rect.height / height, rect.width / minWidth)
        guard fit > 0 else { return }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let transform = NSAffineTransform()
        transform.translateX(by: rect.minX, yBy: rect.midY - height * fit / 2)
        transform.scale(by: fit)
        transform.concat()
        draw(NSRect(x: 0, y: 0, width: rect.width / fit, height: height))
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
            if let marker = edge.marker {
                let tip = edge.markerAtStart ? 0 : route.points.count - 1
                let neighbour = tip + (edge.markerAtStart ? 1 : -1)
                drawMarker(marker, at: up(route.points[tip]), toward: up(route.points[neighbour]), theme: theme, scale: scale)
            }
        }
        for (index, node) in nodes.enumerated() {
            guard let frame = layout.frames[node.id].map(up) else { continue }
            let found = highlight(index)
            (found ?? theme.diagramNode).setFill()
            theme.diagramStroke.setStroke()
            let path: NSBezierPath
            switch node.shape {
            case .initial, .final:
                theme.diagramInk.setFill()
                theme.diagramInk.setStroke()
                if node.shape == .final {
                    NSBezierPath(ovalIn: frame).stroke()
                    NSBezierPath(ovalIn: frame.insetBy(dx: 4 * scale, dy: 4 * scale)).fill()
                } else { NSBezierPath(ovalIn: frame).fill() }
                continue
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
            case .rect, .classBox:
                path = SafePath.rounded(frame, radius: 6 * scale)
            }
            path.fill()
            path.lineWidth = 1
            path.stroke()
            let label = flowLabel(node.label, edge: false, scale: scale, color: found == nil ? theme.diagramInk : theme.findInk)
            drawWrapped(label, width: 156 * scale, centredIn: frame)
            if node.shape == .classBox, let name = node.label.split(separator: "\n").first, node.label.contains("\n") {
                let header = label.attributedSubstring(from: NSRange(location: 0, length: name.utf16.count))
                let height = header.boundingRect(with: NSSize(width: 156 * scale, height: .greatestFiniteMagnitude),
                                                 options: [.usesLineFragmentOrigin, .usesFontLeading]).height
                let y = frame.maxY - 8 * scale - ceil(height)
                NSBezierPath.strokeLine(from: NSPoint(x: frame.minX, y: y), to: NSPoint(x: frame.maxX, y: y))
            }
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

    private static func drawMarker(_ marker: MermaidDiagram.Edge.Marker, at tip: NSPoint, toward other: NSPoint,
                                   theme: HBTheme, scale: CGFloat) {
        let angle = atan2(other.y - tip.y, other.x - tip.x)
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
            NSPoint(x: tip.x + (x * cos(angle) - y * sin(angle)) * scale,
                    y: tip.y + (x * sin(angle) + y * cos(angle)) * scale)
        }
        let diamond = marker == .composition || marker == .aggregation
        let path = NSBezierPath()
        path.move(to: point(diamond ? 6 : 10, -5))
        path.line(to: tip)
        path.line(to: point(diamond ? 6 : 10, 5))
        if marker != .association {
            if diamond { path.line(to: point(12, 0)) }
            path.close()
            (marker == .composition ? theme.accent : theme.diagramFill).setFill()
            path.fill()
            theme.accent.setFill()
        }
        path.lineWidth = 1.5 * scale
        path.stroke()
    }

    /// Text wrapped at `width`, centred in `frame`.
    private static func drawWrapped(_ text: NSAttributedString, width: CGFloat, centredIn frame: NSRect) {
        let size = text.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        text.draw(with: NSRect(x: frame.midX - width / 2, y: frame.midY - ceil(size.height) / 2, width: width, height: ceil(size.height)),
                  options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    private static func rowHeight(_ message: MermaidDiagram.Message) -> CGFloat {
        switch message.event {
        case .activate, .deactivate, .end: return 10
        case .group, .branch: return 26
        case .note: return 34
        default: return message.from == message.to ? 51 : 38
        }
    }

    static func sequenceHeight(_ messages: [MermaidDiagram.Message]) -> CGFloat {
        messages.reduce(54) { $0 + rowHeight($1) }
    }

    private static func drawSequence(actors: [String], messages: [MermaidDiagram.Message], in rect: NSRect, theme: HBTheme, scale: CGFloat, highlight: (Int) -> NSColor?) {
        drawRows(in: rect, scale: scale, height: sequenceHeight(messages), minWidth: max(320, CGFloat(actors.count) * 126)) { area in
            let gap = area.width / CGFloat(max(actors.count, 1))
            var xOf = [String: CGFloat]()
            for (index, actor) in actors.enumerated() {
                let x = gap * (CGFloat(index) + 0.5)
                xOf[actor] = x
                let width = min(170, gap - 12)
                let box = NSRect(x: x - width / 2, y: area.maxY - 32, width: width, height: 26)
                theme.diagramNode.setFill()
                SafePath.rounded(box, radius: 6).fill()
                rowLabel(actor, in: box, theme: theme, found: highlight(index), bold: true, centered: true)
                theme.diagramStroke.setStroke()
                NSBezierPath.strokeLine(from: NSPoint(x: x, y: box.minY), to: NSPoint(x: x, y: 6))
            }
            // Draw the frames and activations under the arrows they span.
            var top = area.maxY - 40
            var groups = [(y: CGFloat, inset: CGFloat)]()
            var active = [String: [CGFloat]]()
            func activation(_ actor: String, _ start: CGFloat, _ end: CGFloat, _ level: Int) {
                guard let x = xOf[actor] else { return }
                let bar = NSRect(x: x - 4 + CGFloat(min(level, 5)) * 3, y: end, width: 8, height: start - end)
                theme.diagramNode.setFill()
                bar.fill()
                theme.diagramStroke.setStroke()
                NSBezierPath(rect: bar).stroke()
            }
            for (index, message) in messages.enumerated() {
                let h = rowHeight(message)
                defer { top -= h }
                let y = top - (message.event == .activate || message.event == .deactivate ? 5 : 26)
                if message.activation == true || message.event == .activate { active[message.to, default: []].append(y) }
                if message.activation == false || message.event == .deactivate, let start = active[message.from]?.popLast() {
                    activation(message.from, start, y, active[message.from]?.count ?? 0)
                }
                let found = highlight(actors.count + index)
                switch message.event {
                case .group, .branch:
                    if message.event == .group { groups.append((top, 3 + CGFloat(min(8, groups.count)) * 8)) }
                    guard let frame = groups.last else { continue }
                    let band = NSRect(x: frame.inset, y: top - 23, width: area.width - frame.inset * 2, height: 23)
                    theme.diagramNode.setFill()
                    SafePath.rounded(band, radius: 4).fill()
                    rowLabel(message.text, in: band.insetBy(dx: 6, dy: 0), theme: theme, found: found, bold: true)
                case .end:
                    guard let frame = groups.popLast() else { continue }
                    theme.diagramStroke.setStroke()
                    SafePath.rounded(NSRect(x: frame.inset, y: top - 4, width: area.width - 2 * frame.inset, height: frame.y - top + 4), radius: 5).stroke()
                default: break
                }
            }
            for (actor, starts) in active {
                for (level, y) in starts.enumerated() { activation(actor, y, 6, level) }
            }
            top = area.maxY - 40
            for (index, message) in messages.enumerated() {
                defer { top -= rowHeight(message) }
                guard let a = xOf[message.from], let b = xOf[message.to], message.event != .activate, message.event != .deactivate else { continue }
                let found = highlight(actors.count + index)
                if case .note(let side) = message.event {
                    let w = min(area.width - 32, max(132, abs(a - b) + 84))
                    let left = side == "left of" ? a - w - 10 : side == "right of" ? a + 10 : (a + b - w) / 2
                    let box = NSRect(x: max(16, min(area.width - w - 16, left)), y: top - 29, width: w, height: 24)
                    theme.diagramNode.setFill()
                    theme.accent.setStroke()
                    let path = SafePath.rounded(box, radius: 4)
                    path.fill()
                    path.stroke()
                    rowLabel(message.text, in: box, theme: theme, found: found, centered: true)
                    continue
                }
                let y = top - 26, same = a == b
                let tip = NSPoint(x: b, y: same ? y - 16 : y)
                let path = NSBezierPath()
                path.move(to: NSPoint(x: a, y: y))
                var lastX = a
                if same {
                    lastX += a > area.midX ? -36 : 36
                    path.line(to: NSPoint(x: lastX, y: y))
                    path.line(to: NSPoint(x: lastX, y: tip.y))
                }
                path.line(to: tip)
                theme.accent.setStroke()
                theme.accent.setFill()
                if message.dashed { path.setLineDash([3, 3], count: 2, phase: 0) }
                path.stroke()
                let last = NSPoint(x: lastX, y: tip.y)
                if message.arrow { arrowhead(from: last, to: tip, size: 9) }
                if message.event == .exchange {
                    arrowhead(from: NSPoint(x: same ? lastX : b, y: y), to: NSPoint(x: a, y: y), size: 9)
                }
                if message.event == .openArrow { drawMarker(.association, at: tip, toward: last, theme: theme, scale: 1) }
                if message.event == .cross {
                    for dy in [-4, 4] as [CGFloat] {
                        NSBezierPath.strokeLine(from: NSPoint(x: b - 4, y: y + dy), to: NSPoint(x: b + 4, y: y - dy))
                    }
                }
                let label = NSRect(x: same ? a - gap / 2 + 8 : min(a, b) + 8, y: y + 2, width: same ? gap - 16 : abs(a - b) - 16, height: 21)
                rowLabel(message.text, in: label, theme: theme, found: found, centered: true)
            }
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
