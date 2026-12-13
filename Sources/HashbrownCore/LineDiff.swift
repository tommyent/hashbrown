import Foundation

/// One line of a comparison between two versions of a text.
public struct DiffLine: Equatable, Sendable {
    public enum Kind: Sendable { case same, added, removed, gap }
    public var kind: Kind
    public var text: String
    /// For a changed line, the line it became or came from, when there is one: shown together, word by word.
    public var partner: String?

    public init(_ kind: Kind, _ text: String, partner: String? = nil) {
        self.kind = kind
        self.text = text
        self.partner = partner
    }
}

public enum LineDiff {
    /// The lines that differ between `old` and `new`, each change with `context` unchanged lines around it.
    /// A `gap` line stands for the unchanged lines left out between two changes. Empty when the texts match.
    /// `pairLimit` is the most pairs of removed and added lines one stretch is matched over (`pair`): a caller that
    /// only counts the changes gives a small one.
    public static func lines(old: String, new: String, context: Int = 3, pairLimit: Int = LineDiff.pairLimit) -> [DiffLine] {
        func split(_ text: String) -> [String] {
            var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
            if lines.last == "" { lines.removeLast() }
            return lines
        }
        let before = split(old)
        let after = split(new)
        var removed = Set<Int>()
        var added = Set<Int>()
        for change in after.difference(from: before) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        guard !removed.isEmpty || !added.isEmpty else { return [] }
        // Both versions as one list, removed lines before the added ones that replace them.
        var all: [DiffLine] = []
        var i = 0
        var j = 0
        while i < before.count || j < after.count {
            if i < before.count, removed.contains(i) {
                all.append(DiffLine(.removed, before[i]))
                i += 1
            } else if j < after.count, added.contains(j) {
                all.append(DiffLine(.added, after[j]))
                j += 1
            } else if j < after.count {
                all.append(DiffLine(.same, after[j]))
                i += 1
                j += 1
            } else {
                break
            }
        }
        pair(&all, limit: pairLimit)
        var keep = Array(repeating: false, count: all.count)
        for (index, line) in all.enumerated() where line.kind != .same {
            for near in max(0, index - context)...min(all.count - 1, index + context) { keep[near] = true }
        }
        var result: [DiffLine] = []
        for (index, line) in all.enumerated() {
            if keep[index] {
                result.append(line)
            } else if result.last?.kind != .gap, !result.isEmpty {
                result.append(DiffLine(.gap, ""))
            }
        }
        if result.last?.kind == .gap { result.removeLast() }
        return result
    }

    /// Pairs between what went and what came, strongest first: `score` says how alike two are (0 or less for not at all),
    /// each pairs at most once, and of equal scores the pair nearer in order wins. Taking them in the order they went
    /// let a weak match take a strong one's partner.
    public static func strongestPairs(_ gone: [Int], _ came: [Int], score: (Int, Int) -> Int) -> [Int: Int] {
        var candidates: [(score: Int, distance: Int, gone: Int, came: Int)] = []
        for (a, old) in gone.enumerated() {
            for (b, new) in came.enumerated() {
                let alike = score(old, new)
                if alike > 0 { candidates.append((alike, abs(a - b), old, new)) }
            }
        }
        candidates.sort { ($1.score, $0.distance, $0.gone, $0.came) < ($0.score, $1.distance, $1.gone, $1.came) }
        var pairs: [Int: Int] = [:]
        var taken = Set<Int>()
        for candidate in candidates where pairs[candidate.gone] == nil && !taken.contains(candidate.came) {
            pairs[candidate.gone] = candidate.came
            taken.insert(candidate.came)
        }
        return pairs
    }

    /// The words of `line` that aren't in `partner`, as ranges of `line` (UTF-16): what changed in a line shown with
    /// the line it became or came from. Spaces between two changed words go with them.
    public static func changedWords(in line: String, against partner: String) -> [NSRange] {
        let pattern = try! NSRegularExpression(pattern: "[\\p{L}\\p{N}_]+|\\s+|[^\\p{L}\\p{N}_\\s]+")
        func tokens(_ text: String) -> [(String, NSRange)] {
            pattern.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).map { ((text as NSString).substring(with: $0.range), $0.range) }
        }
        let own = tokens(line), other = tokens(partner)
        var gone = Set<Int>()
        for change in other.map(\.0).difference(from: own.map(\.0)) {
            if case .remove(let offset, _, _) = change { gone.insert(offset) }
        }
        var ranges: [NSRange] = []
        // A space right after a changed word, joined to it if the next word changed too.
        var space: NSRange?
        for (index, token) in own.enumerated() {
            let blank = token.0.allSatisfy(\.isWhitespace)
            if gone.contains(index), !blank {
                let reach = space.map(NSMaxRange) ?? ranges.last.map(NSMaxRange)
                if let last = ranges.last, reach == token.1.location { ranges[ranges.count - 1] = NSUnionRange(last, token.1) } else { ranges.append(token.1) }
                space = nil
            } else if blank, space == nil, let last = ranges.last, NSMaxRange(last) == token.1.location {
                space = token.1
            } else {
                space = nil
            }
        }
        return ranges
    }

    /// The most pairs of removed and added lines one stretch is matched over: 200 lines rewritten into 200.
    public static let pairLimit = 40_000

    /// In each stretch of changes (blank lines left as they were don't end one: they stand between paragraphs), a
    /// removed line moves to just above the added line that shares most of its words, and each knows the other; one
    /// alone with one, too. The rest stay where they were. (A changed paragraph stood above an unrelated new one.)
    static func pair(_ all: inout [DiffLine], limit: Int) {
        func words(_ line: String) -> Set<Substring> { Set(line.split { !$0.isLetter && !$0.isNumber }) }
        func blank(_ line: DiffLine) -> Bool { line.kind == .same && line.text.allSatisfy(\.isWhitespace) }
        var start = 0
        while start < all.count {
            guard all[start].kind != .same else { start += 1; continue }
            var end = start
            var next = start
            while next < all.count, all[next].kind != .same || blank(all[next]) {
                if all[next].kind != .same { end = next }
                next += 1
            }
            let stretch = Array(all[start...end])
            // Each line's words, read once: read again for every pair, 1,000 rewritten lines took 7.8 s.
            let bags: [Set<Substring>] = stretch.map { $0.kind == .same ? [] : words($0.text) }
            let gone = stretch.indices.filter { stretch[$0].kind == .removed && !bags[$0].isEmpty }
            let came = stretch.indices.filter { stretch[$0].kind == .added && !bags[$0].isEmpty }
            // Strongest first: taken in the order they went, a line sharing one word took a changed line's partner.
            // shortcut: a run with more pairs than `limit` is left unmatched, since the pairs are the square of its
            // length; match within a window of nearby lines if word marks are missed in such rewrites.
            var became = gone.count * came.count > limit ? [:] : strongestPairs(gone, came) { bags[$0].intersection(bags[$1]).count }
            // One alone with one is a change of that line, words in common or not.
            if became.isEmpty, gone.count == 1, came.count == 1 { became[gone[0]] = came[0] }
            let from = Dictionary(uniqueKeysWithValues: became.map { ($1, $0) })
            var ordered: [DiffLine] = []
            for (index, line) in stretch.enumerated() where became[index] == nil {
                if let old = from[index] {
                    ordered.append(DiffLine(.removed, stretch[old].text, partner: line.text))
                    ordered.append(DiffLine(.added, line.text, partner: stretch[old].text))
                } else {
                    ordered.append(line)
                }
            }
            all.replaceSubrange(start...end, with: ordered)
            start = end + 1
        }
    }
}
