import Foundation

extension MermaidDiagram {
    // State machines and class diagrams share the flowchart's ranking and return lanes.
    static func parseUML(_ lines: ArraySlice<String>, classes: Bool) -> Kind? {
        var direction = Direction.TB
        var nodes = [Node](), edges = [Edge]()
        var positions = [String: Int]()
        var members = [Int: [String]]()
        var body: Int?
        func node(_ id: String, shape: Shape? = nil) -> Int {
            if let i = positions[id] { return i }
            let i = nodes.count
            positions[id] = i
            nodes.append(Node(id: id, label: shape == nil ? id : "", shape: shape ?? (classes ? .classBox : .round)))
            return i
        }
        for line in lines {
            if let i = body {
                if line == "}" { body = nil }
                else if line.contains("{") || line.contains("}") { return nil }
                else { members[i, default: []].append(line) }
                continue
            }
            if line.hasPrefix("direction ") {
                guard let dir = Direction(rawValue: line.dropFirst(10).trimmingCharacters(in: .whitespaces)) else { return nil }
                direction = dir
                continue
            }
            if classes {
                if let match = line.wholeMatch(of: #/class\s+([\w-]+)\s*(\{)?/#) {
                    let i = node(String(match.1))
                    if match.2 != nil { body = i }
                    continue
                }
                if let match = line.wholeMatch(of: #/([\w-]+)\s*:\s*(.+)/#) {
                    members[node(String(match.1)), default: []].append(String(match.2))
                    continue
                }
                // Keep the o in Photo--Album and Album--owner. A separate o marks aggregation.
                guard let m = line.wholeMatch(of: #/(\w+(?:-\w+)*)\s*(?:"([^"]+)"\s*)?(<\|--|--\|>|<\|\.\.|\.\.\|>|\*--|--\*|o--|--o(?=\s|")|<--|-->|<\.\.|\.\.>|--|\.\.)\s*(?:"([^"]+)"\s*)?([\w-]+)(?:\s*:\s*(.+))?/#) else { return nil }
                let from = String(m.1), to = String(m.5), token = String(m.3)
                _ = node(from)
                _ = node(to)
                var label = m.6.map(String.init)
                if m.2 != nil || m.4 != nil {
                    let counts = [m.2, m.4].compactMap { $0.map(String.init) }.joined(separator: " to ")
                    label = label.map { "\($0) (\(counts))" } ?? counts
                }
                let marker: Edge.Marker?
                if token.contains("|") { marker = .inheritance }
                else if token.contains("*") { marker = .composition }
                else if token.contains("o") { marker = .aggregation }
                else if token.count == 3 { marker = .association }
                else { marker = nil }
                edges.append(Edge(from: from, to: to, label: label, dashed: token.contains(".."), arrow: false,
                                  marker: marker, markerAtStart: marker != nil && (token.hasSuffix("--") || token.hasSuffix(".."))))
            } else if let m = line.wholeMatch(of: #/(\[\*\]|[\w-]+?)\s*-->\s*(\[\*\]|[\w-]+)(?:\s*:\s*(.+))?/#) {
                let a = m.1 == "[*]" ? node("[start]", shape: .initial) : node(String(m.1))
                let b = m.2 == "[*]" ? node("[end]", shape: .final) : node(String(m.2))
                edges.append(Edge(from: nodes[a].id, to: nodes[b].id, label: m.3.map(String.init), dashed: false, arrow: true))
            } else if let m = line.wholeMatch(of: #/state\s+"([^"]+)"\s+as\s+([\w-]+)/#) {
                let i = node(String(m.2))
                nodes[i].label = String(m.1)
            } else if let m = line.wholeMatch(of: #/(?:state\s+)?([\w-]+)(?:\s*:\s*(.+))?/#) {
                let i = node(String(m.1))
                if let label = m.2 { nodes[i].label = String(label) }
            } else {
                return nil
            }
        }
        guard body == nil, !nodes.isEmpty else { return nil }
        for (i, fields) in members { nodes[i].label += "\n" + fields.joined(separator: "\n") }
        return classes ? .classes(direction: direction, nodes: nodes, edges: edges)
                       : .state(direction: direction, nodes: nodes, edges: edges)
    }
}
