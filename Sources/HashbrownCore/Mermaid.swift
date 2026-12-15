import Foundation

public struct MermaidDiagram: Equatable, Sendable {
    public enum Direction: String, Sendable { case LR, RL, TB, BT }
    public enum Shape: Equatable, Sendable { case rect, round, diamond, circle, stadium, initial, final, classBox }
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
        public enum Marker: Sendable { case inheritance, composition, aggregation, association }
        public var marker: Marker?
        public var markerAtStart = false
    }
    public enum Kind: Equatable, Sendable {
        case flow(direction: Direction, nodes: [Node], edges: [Edge])
        case state(direction: Direction, nodes: [Node], edges: [Edge])
        case classes(direction: Direction, nodes: [Node], edges: [Edge])
        case gantt(title: String?, tasks: [ScheduledTask])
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
        public enum Event: Equatable, Sendable {
            case message, exchange, cross, openArrow, note(String), group, branch, end, activate, deactivate
        }
        public var event = Event.message
        public var activation: Bool?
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
        if first == "statediagram" || first == "statediagram-v2" || first == "classdiagram" {
            let graph = parseUML(lines.dropFirst(), classes: first == "classdiagram")
            return MermaidDiagram(kind: graph ?? .unsupported(lines[0]), source: source)
        }
        if first == "gantt" {
            return MermaidDiagram(kind: parseGantt(lines.dropFirst()) ?? .unsupported(lines[0]), source: source)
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
        var seen = Set<String>()
        func actor(_ name: String) -> String {
            let shown = aliases[name] ?? name
            if seen.insert(shown).inserted { actors.append(shown) }
            return shown
        }
        var groups = [String]()
        var number: Int?
        let fallback = Kind.unsupported("sequenceDiagram")
        for line in lines {
            if line == "autonumber" { number = 1; continue }
            if let m = line.wholeMatch(of: #/(?i)(?:participant|actor)\s+(.+?)(?:\s+as\s+(.+))?/#) {
                let name = String(m.1)
                if let alias = m.2 { aliases[name] = String(alias) }
                _ = actor(name)
                continue
            }
            if let m = line.wholeMatch(of: #/(?i)note\s+(left of|right of|over)\s+([^,:\s]+)(?:\s*,\s*([^,:\s]+))?\s*:\s*(.+)/#) {
                let first = actor(String(m.2)), last = m.3.map { actor(String($0)) } ?? first
                messages.append(Message(from: first, to: last, text: String(m.4), dashed: false, event: .note(m.1.lowercased())))
                continue
            }
            if let m = line.wholeMatch(of: #/(activate|deactivate)\s+(\S+)/#) {
                let name = actor(String(m.2))
                messages.append(Message(from: name, to: name, text: "", dashed: false,
                                        event: m.1 == "activate" ? .activate : .deactivate))
                continue
            }
            if let m = line.wholeMatch(of: #/(loop|opt|alt|par|else|and|end)(?:\s+.*)?/#) {
                let event: Message.Event
                switch m.1 {
                case "end":
                    guard groups.popLast() != nil else { return fallback }
                    event = .end
                case "else", "and":
                    guard groups.last == (m.1 == "else" ? "alt" : "par") else { return fallback }
                    event = .branch
                default:
                    groups.append(String(m.1))
                    event = .group
                }
                messages.append(Message(from: "", to: "", text: event == .end ? "" : line, dashed: false, event: event))
                continue
            }
            guard let m = line.wholeMatch(of: #/([^:<>]+?)\s*(<<--?>>|--?>>?|--?x|--?\))\s*([+-])?\s*([^:<>]+?)(?:\s*:\s*(.*))?/#) else { return fallback }
            let token = m.2
            let from = actor(String(m.1)), to = actor(String(m.4))
            var text = m.5.map(String.init) ?? ""
            if let next = number {
                text = "\(next). " + text
                number = next + 1
            }
            let event: Message.Event
            if token.hasPrefix("<<") { event = .exchange }
            else if token.hasSuffix("x") { event = .cross }
            else if token.hasSuffix(")") { event = .openArrow }
            else { event = .message }
            messages.append(Message(from: from, to: to, text: text, dashed: token.contains("--"), arrow: token.hasSuffix(">>"),
                                    event: event, activation: m.3.map { $0 == "+" }))
        }
        return groups.isEmpty ? .sequence(actors: actors, messages: messages) : fallback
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
        case .flow(_, let nodes, _), .state(_, let nodes, _), .classes(_, let nodes, _): !nodes.isEmpty
        case .gantt(_, let tasks): !tasks.isEmpty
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
