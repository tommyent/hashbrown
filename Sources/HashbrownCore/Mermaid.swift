import Foundation

public struct MermaidDiagram: Equatable, Sendable {
    public enum Direction: String, Sendable { case LR, RL, TB, BT }
    public enum Shape: Equatable, Sendable { case rect, round, diamond, circle, stadium }
    public struct Node: Equatable, Sendable, Identifiable {
        public var id: String
        public var label: String
        public var shape: Shape
    }
    public struct Edge: Equatable, Sendable {
        public var from: String
        public var to: String
        public var label: String?
        public var dashed: Bool
        public var arrow: Bool
    }
    public enum Kind: Equatable, Sendable {
        case flow(direction: Direction, nodes: [Node], edges: [Edge])
        case sequence(actors: [String], messages: [Message])
        case pie(title: String?, slices: [Slice])
        case unsupported(String)
    }
    public struct Message: Equatable, Sendable {
        public var from: String
        public var to: String
        public var text: String
        public var dashed: Bool
        /// `->>` and `-->>` end in an arrowhead; `->` and `-->` are lines.
        public var arrow = true
    }
    public struct Slice: Equatable, Sendable {
        public var label: String
        public var value: Double
    }

    public var kind: Kind
    public var source: String

    public static func parse(_ source: String) -> MermaidDiagram {
        let lines = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("%%") }
        guard let first = lines.first?.lowercased() else {
            return MermaidDiagram(kind: .unsupported("Empty diagram"), source: source)
        }
        if first.hasPrefix("sequencediagram") {
            return MermaidDiagram(kind: parseSequence(Array(lines.dropFirst())), source: source)
        }
        if first.hasPrefix("pie") {
            return MermaidDiagram(kind: parsePie(Array(lines.dropFirst()), titleLine: lines[0]), source: source)
        }
        if first.hasPrefix("flowchart") || first.hasPrefix("graph") {
            return MermaidDiagram(kind: parseFlow(lines), source: source)
        }
        return MermaidDiagram(kind: .unsupported(lines.first ?? "diagram"), source: source)
    }

    private static func parseFlow(_ lines: [String]) -> Kind {
        var direction = Direction.TB
        let head = lines[0].split(whereSeparator: \.isWhitespace)
        if head.count > 1, let dir = Direction(rawValue: String(head[1]).uppercased()) {
            direction = dir
        }
        var nodes: [String: Node] = [:]
        var order: [String] = []
        var edges: [Edge] = []
        func add(_ id: String, label: String?, shape: Shape) {
            if nodes[id] == nil {
                order.append(id)
                nodes[id] = Node(id: id, label: label ?? id, shape: shape)
            } else if let label, label != id {
                nodes[id]?.label = label
                nodes[id]?.shape = shape
            }
        }
        for line in lines.dropFirst().flatMap(chain) {
            guard let edge = parseEdge(line) else {
                if let node = parseNode(line) { add(node.id, label: node.label, shape: node.shape) }
                continue
            }
            add(edge.from.id, label: edge.from.label, shape: edge.from.shape)
            add(edge.to.id, label: edge.to.label, shape: edge.to.shape)
            edges.append(Edge(from: edge.from.id, to: edge.to.id, label: edge.label, dashed: edge.dashed, arrow: edge.arrow))
        }
        let list = order.compactMap { nodes[$0] }
        return .flow(direction: direction, nodes: list, edges: edges)
    }

    /// `A --> B -->|up| C` as `A --> B` and `B -->|up| C`: each arrow outside a node's brackets and quotes is an edge
    /// of its own. A line with one arrow, or with its label inside the arrow (`-- yes -->`), stays as it is.
    private static func chain(_ line: String) -> [String] {
        let characters = Array(line)
        let arrows = ["-.->", "-->", "==>", "---", "-.-", "==="].map(Array.init)
        var cuts: [Range<Int>] = []
        var depth = 0, quoted = false, at = 0
        while at < characters.count {
            let character = characters[at]
            if character == "\"" { quoted.toggle() }
            if !quoted, "[({".contains(character) { depth += 1 }
            if !quoted, "])}".contains(character) { depth = max(0, depth - 1) }
            if !quoted, depth == 0, let arrow = arrows.first(where: { characters[at...].starts(with: $0) }) {
                var end = at + arrow.count
                // A label between bars after the arrow goes with it.
                let next = characters[end...].firstIndex { $0 != " " } ?? characters.count
                if next < characters.count, characters[next] == "|", let close = characters[(next + 1)...].firstIndex(of: "|") { end = close + 1 }
                cuts.append(at..<end)
                at = end
                continue
            }
            at += 1
        }
        guard cuts.count > 1 else { return [line] }
        let nodes = zip([0] + cuts.map(\.upperBound), cuts.map(\.lowerBound) + [characters.count]).map { String(characters[$0..<$1]).trimmingCharacters(in: .whitespaces) }
        return cuts.indices.map { "\(nodes[$0]) \(String(characters[cuts[$0]])) \(nodes[$0 + 1])" }
    }

    private struct RawNode {
        var id: String
        var label: String?
        var shape: Shape
    }

    /// `A -- yes --> B`, `A -. maybe .-> B`, `A == sure ==> B`: the label written inside the arrow.
    private static let labelledArrow = try? NSRegularExpression(pattern: #"^(.+?)\s+(--|-\.|==)\s+(.+?)\s+(-->|---|\.->|\.-|==>|===)\s*(.+)$"#)

    private static func parseEdge(_ line: String) -> (from: RawNode, to: RawNode, label: String?, dashed: Bool, arrow: Bool)? {
        let whole = NSRange(line.startIndex..., in: line)
        if let match = labelledArrow?.firstMatch(in: line, range: whole), match.numberOfRanges == 6,
           case let parts = (1...5).compactMap({ Range(match.range(at: $0), in: line).map { String(line[$0]) } }), parts.count == 5,
           let from = parseNode(parts[0]), let to = parseNode(parts[4]) {
            return (from, to, parts[2].trimmingCharacters(in: .whitespaces), parts[1] == "-.", parts[3].hasSuffix(">"))
        }
        let patterns: [(String, Bool, Bool)] = [
            ("-.->", true, true),
            ("-->", false, true),
            ("==>", false, true),
            ("---", false, false),
            ("-.-", true, false),
            ("--", false, true)
        ]
        for (token, dashed, arrow) in patterns {
            guard let range = line.range(of: token) else { continue }
            let left = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            var right = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            var label: String?
            if right.hasPrefix("|") {
                let rest = right.dropFirst()
                if let end = rest.firstIndex(of: "|") {
                    label = String(rest[..<end])
                    right = rest[rest.index(after: end)...].trimmingCharacters(in: .whitespaces)
                }
            }
            guard let from = parseNode(left), let to = parseNode(right) else { continue }
            return (from, to, label, dashed, arrow)
        }
        return nil
    }

    private static func parseNode(_ raw: String) -> RawNode? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("subgraph") || text == "end" || text.hasPrefix("direction") { return nil }
        let patterns: [(String, String, Shape)] = [
            ("((", "))", .circle),
            ("([", "])", .stadium),
            ("{", "}", .diamond),
            ("(", ")", .round),
            ("[", "]", .rect),
            (">", "]", .rect)
        ]
        for (open, close, shape) in patterns {
            if let openRange = text.range(of: open), let closeRange = text.range(of: close, options: .backwards), openRange.upperBound <= closeRange.lowerBound {
                let id = String(text[..<openRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let label = String(text[openRange.upperBound..<closeRange.lowerBound])
                if !id.isEmpty { return RawNode(id: id, label: label, shape: shape) }
            }
        }
        let id = text.filter { $0.isLetter || $0.isNumber || $0 == "_" }
        guard !id.isEmpty, id == text || text.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else {
            if text.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) {
                return RawNode(id: text, label: nil, shape: .rect)
            }
            return nil
        }
        return RawNode(id: id, label: nil, shape: .rect)
    }

    private static func parseSequence(_ lines: [String]) -> Kind {
        var actors: [String] = []
        var messages: [Message] = []
        /// `participant U as Owner`: U is written in the messages, Owner is what's shown.
        var aliases: [String: String] = [:]
        func actor(_ name: String) {
            let clean = name.trimmingCharacters(in: .whitespaces)
            let shown = aliases[clean] ?? clean
            guard !shown.isEmpty, !actors.contains(shown) else { return }
            actors.append(shown)
        }
        for line in lines {
            if line.lowercased().hasPrefix("participant ") || line.lowercased().hasPrefix("actor ") {
                let name = line.split(separator: " ", maxSplits: 1).last.map(String.init) ?? ""
                let parts = name.components(separatedBy: " as ").map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count > 1, !parts[0].isEmpty, !parts[1].isEmpty { aliases[parts[0]] = parts.dropFirst().joined(separator: " as ") }
                actor(parts[0])
                continue
            }
            let tokens = ["-->>", "->>", "-->", "->"]
            guard let token = tokens.first(where: { line.contains($0) }), let range = line.range(of: token) else { continue }
            let from = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            var rest = String(line[range.upperBound...])
            var text = ""
            if let colon = rest.firstIndex(of: ":") {
                text = rest[rest.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                rest = String(rest[..<colon]).trimmingCharacters(in: .whitespaces)
            }
            let to = rest.trimmingCharacters(in: .whitespaces)
            actor(from)
            actor(to)
            messages.append(Message(from: aliases[from] ?? from, to: aliases[to] ?? to, text: text, dashed: token.contains("--"), arrow: token.hasSuffix(">>")))
        }
        return .sequence(actors: actors, messages: messages)
    }

    private static func parsePie(_ lines: [String], titleLine: String) -> Kind {
        // `pie title Findings`, `pie showData title "Findings"`, or `title Findings` on a line of its own.
        func titled(_ line: String) -> String? {
            guard let word = line.range(of: "title ", options: .caseInsensitive) else { return nil }
            let text = line[word.upperBound...].trimmingCharacters(in: .whitespaces)
            let bare = text.hasPrefix("\"") && text.hasSuffix("\"") && text.count > 1 ? String(text.dropFirst().dropLast()) : text
            return bare.isEmpty ? nil : bare
        }
        var title = titled(titleLine)
        var slices: [Slice] = []
        for line in lines {
            if line.lowercased().hasPrefix("title ") { title = titled(line) ?? title; continue }
            guard let colon = line.lastIndex(of: ":") else { continue }
            var name = line[..<colon].trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("\""), name.hasSuffix("\"") { name = String(name.dropFirst().dropLast()) }
            let value = Double(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)) ?? 0
            slices.append(Slice(label: String(name), value: value))
        }
        return .pie(title: title, slices: slices)
    }
}

public extension MermaidDiagram.Kind {
    /// There's something to draw: a kind Hashbrown knows, that parsed into nodes, actors or slices. Anything else is
    /// shown as its source.
    var drawable: Bool {
        switch self {
        case .flow(_, let nodes, _): !nodes.isEmpty
        case .sequence(let actors, _): !actors.isEmpty
        case .pie(_, let slices): !slices.isEmpty
        case .unsupported: false
        }
    }

    var isEmptyFlow: Bool {
        if case .flow(_, let nodes, _) = self { return nodes.isEmpty }
        return false
    }
}
