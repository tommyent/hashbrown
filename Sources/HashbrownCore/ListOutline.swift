import Foundation

/// A list as its lines, top to bottom, each with how far in it sits. Indenting an item is a change to one
/// line's depth here, and `list` nests the lines again.
public struct ListLine: Equatable, Sendable {
    public var depth: Int
    public var ordered: Bool
    public var checked: Bool?
    public var inlines: [MDInline]

    public init(depth: Int, ordered: Bool, checked: Bool?, inlines: [MDInline]) {
        self.depth = depth
        self.ordered = ordered
        self.checked = checked
        self.inlines = inlines
    }
}

public enum ListOutline {
    /// The items of a list and of the lists inside them, in the order the page shows them.
    public static func lines(of items: [MDListItem], ordered: Bool, depth: Int = 0) -> [ListLine] {
        items.flatMap { item -> [ListLine] in
            var result = [ListLine(depth: depth, ordered: ordered, checked: item.checked, inlines: item.inlines)]
            for child in item.children {
                if case .list(_, let childOrdered, _, let nested) = child {
                    result += lines(of: nested, ordered: childOrdered, depth: depth + 1)
                }
            }
            return result
        }
    }

    /// Moves a line and the lines under it in or out by one level. Nil when it can't move: the first line has
    /// nothing to go under, a line goes at most one level under the line above it, and the outer level stays.
    public static func shifted(_ lines: [ListLine], at index: Int, by delta: Int) -> [ListLine]? {
        guard lines.indices.contains(index), delta == 1 || delta == -1 else { return nil }
        let depth = lines[index].depth
        if delta == 1, index == 0 || depth > lines[index - 1].depth { return nil }
        if delta == -1, depth == 0 { return nil }
        var result = lines
        var end = index + 1
        while end < lines.count, lines[end].depth > depth { end += 1 }
        for line in index..<end { result[line].depth += delta }
        // A line that moves in joins the list above it, so it's numbered or bulleted as that one is.
        if delta == 1 {
            for above in result[..<index].reversed() {
                if above.depth == depth + 1 { result[index].ordered = above.ordered }
                if above.depth <= depth + 1 { break }
            }
        }
        return result
    }

    /// The lines nested back into a list. A list is numbered if its first line is.
    public static func list(id: UUID, start: Int, lines: [ListLine]) -> MDBlock {
        func take(from first: Int, top: Bool) -> (block: MDBlock, next: Int) {
            let level = lines[first].depth
            var items: [MDListItem] = []
            var index = first
            while index < lines.count, lines[index].depth >= level {
                let line = lines[index]
                index += 1
                var children: [MDBlock] = []
                if index < lines.count, lines[index].depth > line.depth {
                    let nested = take(from: index, top: false)
                    children = [nested.block]
                    index = nested.next
                }
                items.append(MDListItem(checked: line.checked, inlines: line.inlines, children: children))
            }
            let ordered = lines[first].ordered
            return (.list(id: top ? id : UUID(), ordered: ordered, start: top && ordered ? start : 1, items: items), index)
        }
        guard !lines.isEmpty else { return .list(id: id, ordered: false, start: 1, items: []) }
        return take(from: 0, top: true).block
    }
}
