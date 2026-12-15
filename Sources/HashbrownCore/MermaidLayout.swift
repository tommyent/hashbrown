import Foundation

/// Where a flowchart's nodes, edges and edge labels go: geometry only, in points, y growing down from the top left.
/// The page and the PDF draw from it. Ranks follow the edges with any cycle broken, nodes are as wide as their labels
/// (wrapping past a limit), an edge going back against the flow runs around the nodes, and each edge label has room
/// of its own between the ranks.
public struct MermaidLayout: Equatable, Sendable {
    public struct Route: Equatable, Sendable {
        /// From the source's edge to the destination's: the last point is on the destination's boundary.
        public var points: [CGPoint]
        /// Where the edge's label goes, when it has one.
        public var label: CGRect?
        /// It runs back against the flow, around the nodes.
        public var back: Bool
    }
    public var frames: [String: CGRect]
    /// One per edge, in the diagram's order.
    public var routes: [Route]
    public var size: CGSize

    /// `measure` gives a label's size, wrapped at a width: a node's label, or an edge's (`edge`).
    public init(direction: MermaidDiagram.Direction, nodes: [MermaidDiagram.Node], edges: [MermaidDiagram.Edge], scale: CGFloat,
                measure: (_ text: String, _ width: CGFloat, _ edge: Bool) -> CGSize) {
        let s = scale
        let (padX, padY, minWidth, maxWidth, minHeight) = (12 * s, 8 * s, 56 * s, 180 * s, 34 * s)
        let (nodeGap, rankGap, laneGap, labelPad) = (24 * s, 36 * s, 14 * s, 4 * s)
        let horizontal = direction == .LR || direction == .RL
        let count = nodes.count
        let index = Dictionary(nodes.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ends = edges.map { (index[$0.from], index[$0.to]) }

        // Sizes, as (along the flow, across it).
        let sizes: [CGSize] = nodes.map { node in
            let text = measure(node.label, maxWidth - 2 * padX, false)
            var size = CGSize(width: min(max(text.width + 2 * padX, minWidth), maxWidth), height: max(minHeight, text.height + 2 * padY))
            switch node.shape {
            case .initial, .final: size = CGSize(width: 18 * s, height: 18 * s)
            case .diamond: size = CGSize(width: size.width * 1.4, height: size.height * 1.3)
            case .circle: size = CGSize(width: max(size.width, size.height), height: max(size.width, size.height))
            default: break
            }
            return size
        }
        func along(_ size: CGSize) -> CGFloat { horizontal ? size.width : size.height }
        func across(_ size: CGSize) -> CGFloat { horizontal ? size.height : size.width }

        // Edges that close a cycle, found depth first in the order the nodes are written; the rest set the ranks. Kept
        // off the call stack: a file can hold a chain of any length.
        var outgoing = Array(repeating: [Int](), count: count)
        for (edge, (from, to)) in ends.enumerated() { if let from, to != nil { outgoing[from].append(edge) } }
        var back = Set<Int>()
        var state = Array(repeating: 0, count: count) // 0 unseen, 1 on the path, 2 done
        for root in 0..<count where state[root] == 0 {
            var stack = [(node: root, next: 0)]
            state[root] = 1
            while let top = stack.last {
                if top.next < outgoing[top.node].count {
                    stack[stack.count - 1].next += 1
                    let edge = outgoing[top.node][top.next]
                    guard let to = ends[edge].1 else { continue }
                    if state[to] == 1 { back.insert(edge) } else if state[to] == 0 { state[to] = 1; stack.append((to, 0)) }
                } else {
                    state[top.node] = 2
                    stack.removeLast()
                }
            }
        }
        // Longest path over what's left.
        var rank = Array(repeating: 0, count: count)
        var waiting = Array(repeating: 0, count: count)
        for (edge, (_, to)) in ends.enumerated() where !back.contains(edge) { if let to { waiting[to] += 1 } }
        var ready = (0..<count).filter { waiting[$0] == 0 }
        while let node = ready.popLast() {
            for edge in outgoing[node] where !back.contains(edge) {
                guard let to = ends[edge].1 else { continue }
                rank[to] = max(rank[to], rank[node] + 1)
                waiting[to] -= 1
                if waiting[to] == 0 { ready.append(to) }
            }
        }
        let rankCount = (rank.max() ?? 0) + 1
        // Each rank in the order written, then (from the second on) by where the nodes leading to it sit.
        var ranks = Array(repeating: [Int](), count: rankCount)
        for node in 0..<count { ranks[rank[node]].append(node) }
        var incoming = Array(repeating: [Int](), count: count)
        for (edge, (from, to)) in ends.enumerated() where !back.contains(edge) { if let from, let to { incoming[to].append(from) } }
        var place = Array(repeating: 0.0, count: count)
        for (r, list) in ranks.enumerated() {
            if r > 0 {
                let keyed = list.enumerated().map { offset, node -> (Double, Int, Int) in
                    let from = incoming[node]
                    return (from.isEmpty ? Double(offset) : from.map { place[$0] }.reduce(0, +) / Double(from.count), offset, node)
                }
                ranks[r] = keyed.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
            }
            for (offset, node) in ranks[r].enumerated() { place[node] = Double(offset) }
        }

        // Labels, as (along, across), and the room between ranks: each forward edge's label sits in the gap after
        // its source's rank, so a gap is at least as deep as its labels.
        let labelSizes: [CGSize?] = edges.map { edge in
            edge.label.map { measure($0, maxWidth, true) }.map { CGSize(width: $0.width + 2 * labelPad, height: $0.height + labelPad) }
        }
        var gaps = Array(repeating: rankGap, count: rankCount)
        for (edge, size) in labelSizes.enumerated() {
            guard let size, !back.contains(edge), let from = ends[edge].0 else { continue }
            gaps[rank[from]] = max(gaps[rank[from]], along(size) + 2 * laneGap)
        }
        let backEdges = ends.indices.filter { back.contains($0) && ends[$0].0 != nil && ends[$0].1 != nil }
        let margin = backEdges.isEmpty ? 0 : laneGap + 4 * s * CGFloat(min(backEdges.count, 3))

        // Along the flow: each rank as deep as its deepest node, the gaps between, margins for routes going back.
        var rankStart = Array(repeating: CGFloat(0), count: rankCount)
        var depth = Array(repeating: CGFloat(0), count: rankCount)
        var u = margin
        for r in 0..<rankCount {
            depth[r] = ranks[r].map { along(sizes[$0]) }.max() ?? 0
            rankStart[r] = u
            u += depth[r] + (r < rankCount - 1 ? gaps[r] : 0)
        }
        let alongTotal = u + margin
        // Across: each rank's nodes side by side, centred on the widest rank.
        let widths = ranks.map { list in list.map { across(sizes[$0]) }.reduce(0, +) + nodeGap * CGFloat(max(list.count - 1, 0)) }
        let widest = widths.max() ?? 0
        var box = Array(repeating: CGRect.zero, count: count) // (x along, y across)
        for (r, list) in ranks.enumerated() {
            var v = (widest - widths[r]) / 2
            for node in list {
                let size = sizes[node]
                box[node] = CGRect(x: rankStart[r] + (depth[r] - along(size)) / 2, y: v, width: along(size), height: across(size))
                v += across(size) + nodeGap
            }
        }

        // Routes, in (along, across). A forward edge runs straight from the source's far side to the destination's
        // near side; one going back leaves into the gap after its source, runs down a lane past every node, and comes
        // into the destination from the gap before it.
        // shortcut: a forward edge across several ranks is straight and can cross a node between; route it through
        // the gaps if diagrams with long edges come up.
        var lane = widest + laneGap
        var abstract: [(points: [CGPoint], label: CGRect?, back: Bool)] = []
        for (edge, (from, to)) in ends.enumerated() {
            guard let from, let to else { abstract.append(([], nil, false)); continue }
            let (a, b) = (box[from], box[to])
            let size = labelSizes[edge].map { CGSize(width: along($0), height: across($0)) }
            if !back.contains(edge) {
                let start = CGPoint(x: a.maxX, y: a.midY), end = CGPoint(x: b.minX, y: b.midY)
                var label: CGRect?
                if let size {
                    // In the gap after the source's rank, on the line.
                    let gapMid = rankStart[rank[from]] + depth[rank[from]] + gaps[rank[from]] / 2
                    let t = end.x == start.x ? 0.5 : (gapMid - start.x) / (end.x - start.x)
                    let y = start.y + (end.y - start.y) * min(max(t, 0), 1)
                    label = CGRect(x: gapMid - size.width / 2, y: y - size.height / 2, width: size.width, height: size.height)
                }
                abstract.append(([start, end], label, false))
            } else {
                let k = backEdges.firstIndex(of: edge) ?? 0
                let step = 4 * s * CGFloat(k % 3)
                let out = rank[from] < rankCount - 1 ? rankStart[rank[from]] + depth[rank[from]] + laneGap / 2 + step : alongTotal - margin + laneGap / 2 + step
                let into = rank[to] > 0 ? rankStart[rank[to]] - laneGap / 2 - step : margin - laneGap / 2 - step
                let (exitV, entryV) = (a.midY + a.height / 4, b.midY + b.height / 4)
                let points = [CGPoint(x: a.maxX, y: exitV), CGPoint(x: out, y: exitV), CGPoint(x: out, y: lane),
                              CGPoint(x: into, y: lane), CGPoint(x: into, y: entryV), CGPoint(x: b.minX, y: entryV)]
                var label: CGRect?
                if let size {
                    label = CGRect(x: (out + into) / 2 - size.width / 2, y: lane + labelPad, width: size.width, height: size.height)
                }
                abstract.append((points, label, true))
                lane += laneGap + (size.map { $0.height + labelPad } ?? 0)
            }
        }
        // Past the last lane and its label, by a lane's gap.
        let acrossTotal = backEdges.isEmpty ? widest : lane

        // Into the page's directions: (along, across) to (x, y), the flow running down, up, right or left.
        let total = CGSize(width: horizontal ? alongTotal : acrossTotal, height: horizontal ? acrossTotal : alongTotal)
        func point(_ p: CGPoint) -> CGPoint {
            switch direction {
            case .TB: CGPoint(x: p.y, y: p.x)
            case .BT: CGPoint(x: p.y, y: alongTotal - p.x)
            case .LR: p
            case .RL: CGPoint(x: alongTotal - p.x, y: p.y)
            }
        }
        func rect(_ r: CGRect) -> CGRect {
            let (a, b) = (point(r.origin), point(CGPoint(x: r.maxX, y: r.maxY)))
            return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        }
        frames = Dictionary(nodes.enumerated().map { ($1.id, rect(box[$0])) }, uniquingKeysWith: { first, _ in first })
        routes = abstract.map { Route(points: $0.points.map(point), label: $0.label.map(rect), back: $0.back) }
        size = total
    }
}
