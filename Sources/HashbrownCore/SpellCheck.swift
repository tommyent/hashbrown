import Foundation

/// Pure spell-checking range helpers shared by the page, table cells, and unit tests.
public enum SpellCheck {
    /// Returns whether a link's visible text is just the link's own target (autolink, bare URL, email,
    /// or path-as-label), so targets aren't underlined while prose link text still is.
    public static func isLinkTarget(displayed: String, target: String) -> Bool {
        let shown = displayed.trimmingCharacters(in: .whitespacesAndNewlines)
        let dest = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !shown.isEmpty, !dest.isEmpty else { return false }
        if let wiki = WikiLink(dest) { return !dest.contains("|") && shown == wiki.words }
        if shown.caseInsensitiveCompare(dest) == .orderedSame { return true }
        if "mailto:\(shown)".caseInsensitiveCompare(dest) == .orderedSame { return true }
        if "https://\(shown)".caseInsensitiveCompare(dest) == .orderedSame { return true }
        if "http://\(shown)".caseInsensitiveCompare(dest) == .orderedSame { return true }
        return false
    }

    /// Returns merged, sorted UTF-16 ranges in inline Markdown source (such as a table cell being edited)
    /// that must not be underlined or offered spelling suggestions: code spans, math, link/image targets,
    /// autolinks and bare URLs/emails, footnote markers, and inline HTML tags (plus `<code>`/`<kbd>` bodies).
    public static func ignoredRanges(in markdown: String) -> [NSRange] {
        guard !markdown.isEmpty else { return [] }
        var raw: [Range<String.Index>] = []
        scan(markdown[...], allowBare: true, into: &raw)
        guard !raw.isEmpty else { return [] }

        raw.sort { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        merged.reserveCapacity(raw.count)
        for range in raw {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                if range.upperBound > last.upperBound {
                    merged[merged.count - 1] = last.lowerBound..<range.upperBound
                }
            } else {
                merged.append(range)
            }
        }

        // Convert sorted String.Index ranges to UTF-16 NSRanges in a single linear pass.
        var out: [NSRange] = []
        out.reserveCapacity(merged.count)
        var cursor = markdown.startIndex
        var utf16Offset = 0
        for range in merged {
            utf16Offset += markdown.utf16.distance(from: cursor, to: range.lowerBound)
            let start = utf16Offset
            let length = markdown.utf16.distance(from: range.lowerBound, to: range.upperBound)
            utf16Offset += length
            cursor = range.upperBound
            if length > 0 { out.append(NSRange(location: start, length: length)) }
        }
        return out
    }

    /// Returns whether `range` intersects any range in a sorted list of UTF-16 ranges.
    public static func intersects(_ range: NSRange, anyOf ignored: [NSRange]) -> Bool {
        guard range.length > 0, !ignored.isEmpty else { return false }
        let start = range.location
        let end = NSMaxRange(range)
        var lo = 0
        var hi = ignored.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if NSMaxRange(ignored[mid]) <= start {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo < ignored.count && ignored[lo].location < end
    }

    /// Returns whether a UTF-16 character index falls inside any range in a sorted list of UTF-16 ranges.
    public static func contains(_ index: Int, in ignored: [NSRange]) -> Bool {
        intersects(NSRange(location: index, length: 1), anyOf: ignored)
    }

    private static func scan(_ slice: Substring, allowBare: Bool, into out: inout [Range<String.Index>]) {
        var s = slice
        var previous: Character?
        var codeTagDepth = 0
        var codeTagStart: String.Index?

        while !s.isEmpty {
            let start = s.startIndex
            let ch = s[start]

            // Escaped character: skip both so \` or \$ does not open a span.
            if ch == "\\", s.index(after: start) < s.endIndex {
                let afterFirst = s.index(after: start)
                previous = s[afterFirst]
                s = s[s.index(after: afterFirst)...]
                continue
            }

            // Fenced code block at line start (``` or ~~~), e.g. inside a multi-line callout body.
            if (previous == nil || previous == "\n"), (ch == "`" || ch == "~"),
               let end = fencedCodeEnd(s) {
                out.append(start..<end)
                previous = "\n"
                s = s[end...]
                continue
            }

            // Code span (`...`, ``...``).
            if ch == "`" {
                if let end = codeSpanEnd(s) {
                    out.append(start..<end)
                    previous = "`"
                    s = s[end...]
                    continue
                }
                let run = s.prefix { $0 == "`" }
                previous = "`"
                s = s[run.endIndex...]
                continue
            }

            // Image ![alt](target ...).
            if s.hasPrefix("![") {
                if let parsed = linkMatch(s.dropFirst()) {
                    scan(parsed.label, allowBare: false, into: &out)
                    out.append(parsed.targetRange)
                    previous = ")"
                    s = s[parsed.end...]
                    continue
                }
            }

            // Footnote marker [^label].
            if s.hasPrefix("[^"), let close = s.firstIndex(of: "]") {
                let label = s[s.index(start, offsetBy: 2)..<close]
                if !label.isEmpty, !label.contains(where: { $0.isWhitespace || $0 == "[" || $0 == "^" }) {
                    let end = s.index(after: close)
                    out.append(start..<end)
                    previous = "]"
                    s = s[end...]
                    continue
                }
            }

            // Link [label](target ...).
            if ch == "[" {
                if let parsed = linkMatch(s) {
                    if isLinkTarget(displayed: String(parsed.label), target: parsed.dest) {
                        out.append(start..<parsed.end)
                    } else {
                        scan(parsed.label, allowBare: false, into: &out)
                        out.append(parsed.targetRange)
                    }
                    previous = ")"
                    s = s[parsed.end...]
                    continue
                }
                if allowBare, previous != "!", s.hasPrefix("[["),
                   let close = s.dropFirst(2).firstIndex(where: { $0 == "]" || $0 == "[" || $0.isNewline }),
                   s[close...].hasPrefix("]]") {
                    let rest = s[close...].dropFirst(2)
                    let source = s[..<rest.startIndex]
                    if WikiLink(String(source)) != nil {
                        out.append(start..<(source.firstIndex(of: "|") ?? rest.startIndex))
                        previous = "]"
                        s = rest
                        continue
                    }
                }
            }

            // Angle autolink (<https://...>, <user@host>) or inline HTML tag (<kbd>, <a href=...>, <!-- ... -->).
            if ch == "<" {
                if let end = autolinkEnd(s) {
                    out.append(start..<end)
                    previous = ">"
                    s = s[end...]
                    continue
                }
                if let (rawTag, rest) = InlineParser.htmlTag(s) {
                    let end = rest.startIndex
                    out.append(start..<end)
                    if let parsedTag = InlineTag(rawTag), parsedTag.name == "code" || parsedTag.name == "kbd" {
                        if parsedTag.closing {
                            if codeTagDepth > 0 {
                                codeTagDepth -= 1
                                if codeTagDepth == 0, let openAt = codeTagStart {
                                    out.append(openAt..<end)
                                    codeTagStart = nil
                                }
                            }
                        } else if !parsedTag.selfClosed {
                            if codeTagDepth == 0 { codeTagStart = start }
                            codeTagDepth += 1
                        }
                    }
                    previous = ">"
                    s = rest
                    continue
                }
            }

            // Inline math ($...$ or $$...$$).
            if ch == "$" {
                if let end = displayMathEnd(s) ?? inlineMathEnd(s) {
                    out.append(start..<end)
                    previous = "$"
                    s = s[end...]
                    continue
                }
            }

            // Bare URL or email starting a word.
            if allowBare, !(previous?.isLetter == true || previous?.isNumber == true) {
                if let end = bareURLEnd(s) ?? bareEmailEnd(s) {
                    out.append(start..<end)
                    previous = s[s.index(before: end)]
                    s = s[end...]
                    continue
                }
            }

            previous = ch
            s = s[s.index(after: start)...]
        }

        if codeTagDepth > 0, let openAt = codeTagStart {
            out.append(openAt..<slice.endIndex)
        }
    }

    private static func fencedCodeEnd(_ s: Substring) -> String.Index? {
        guard let fence = s.first, fence == "`" || fence == "~" else { return nil }
        let count = s.prefix { $0 == fence }.count
        guard count >= 3 else { return nil }
        guard let firstNewline = s.firstIndex(of: "\n") else { return nil }
        let info = s[s.index(s.startIndex, offsetBy: count)..<firstNewline]
        if fence == "`", info.contains("`") { return nil }
        var i = s.index(after: firstNewline)
        while i < s.endIndex {
            let lineEnd = s[i...].firstIndex(of: "\n") ?? s.endIndex
            let trimmed = s[i..<lineEnd].drop { $0 == " " }
            let closing = trimmed.prefix { $0 == fence }
            if closing.count >= count && trimmed[closing.endIndex...].allSatisfy({ $0 == " " || $0 == "\r" }) {
                return lineEnd < s.endIndex ? s.index(after: lineEnd) : s.endIndex
            }
            if lineEnd == s.endIndex { return s.endIndex }
            i = s.index(after: lineEnd)
        }
        return s.endIndex
    }

    private static func codeSpanEnd(_ s: Substring) -> String.Index? {
        let count = s.prefix { $0 == "`" }.count
        guard count > 0 else { return nil }
        let body = s.dropFirst(count)
        var i = body.startIndex
        while i < body.endIndex {
            guard body[i] == "`" else {
                i = body.index(after: i)
                continue
            }
            let run = body[i...].prefix { $0 == "`" }
            if run.count == count { return run.endIndex }
            i = run.endIndex
        }
        return nil
    }

    private static func linkMatch(_ s: Substring) -> (label: Substring, dest: String, targetRange: Range<String.Index>, end: String.Index)? {
        guard s.first == "[" else { return nil }
        var i = s.index(after: s.startIndex)
        let labelStart = i
        var open = 0
        while i < s.endIndex {
            let ch = s[i]
            if ch == "\\" {
                i = s.index(i, offsetBy: 2, limitedBy: s.endIndex) ?? s.endIndex
                continue
            }
            if ch == "]" {
                if open == 0 { break }
                open -= 1
            } else if ch == "[" {
                open += 1
            } else if ch == "\n" {
                return nil
            }
            i = s.index(after: i)
        }
        guard i < s.endIndex, s[i] == "]" else { return nil }
        let label = s[labelStart..<i]
        let openParen = s.index(after: i)
        guard openParen < s.endIndex, s[openParen] == "(" else { return nil }
        var j = s.index(after: openParen)
        while j < s.endIndex, s[j] != ")" && s[j] != "\n" {
            j = s.index(after: j)
        }
        guard j < s.endIndex, s[j] == ")" else { return nil }
        let inner = s[s.index(after: openParen)..<j]
        let end = s.index(after: j)
        // Skip the destination itself; if a quoted title follows whitespace, leave the title checkable.
        let destEnd: String.Index
        if let space = inner.firstIndex(where: \.isWhitespace) {
            destEnd = space
        } else {
            destEnd = end
        }
        let dest = String(inner[..<(inner.firstIndex(where: \.isWhitespace) ?? inner.endIndex)])
        return (label, dest, openParen..<destEnd, end)
    }

    private static func autolinkEnd(_ s: Substring) -> String.Index? {
        guard s.first == "<" else { return nil }
        var i = s.index(after: s.startIndex)
        let innerStart = i
        while i < s.endIndex, s[i] != ">" && s[i] != "\n" && s[i] != " " {
            i = s.index(after: i)
        }
        guard i < s.endIndex, s[i] == ">" else { return nil }
        let raw = s[innerStart..<i]
        guard raw.contains(".") || raw.contains("@") else { return nil }
        return s.index(after: i)
    }

    private static func displayMathEnd(_ s: Substring) -> String.Index? {
        guard s.hasPrefix("$$") else { return nil }
        let after = s.dropFirst(2)
        guard !after.isEmpty else { return nil }
        var i = after.startIndex
        while i < after.endIndex {
            if after[i] == "\\" {
                i = after.index(i, offsetBy: 2, limitedBy: after.endIndex) ?? after.endIndex
                continue
            }
            if after[i...].hasPrefix("$$"), i > after.startIndex {
                return after.index(i, offsetBy: 2)
            }
            i = after.index(after: i)
        }
        return nil
    }

    private static func inlineMathEnd(_ s: Substring) -> String.Index? {
        guard s.first == "$", !s.hasPrefix("$$") else { return nil }
        let after = s.dropFirst()
        guard let next = after.first, next != " ", next != "\n", next != "$" else { return nil }
        var i = after.startIndex
        var body = ""
        while i < after.endIndex {
            if after[i] == "\n" { return nil }
            if after[i] == "$" {
                if !body.reversed().prefix(while: { $0 == "\\" }).count.isMultiple(of: 2) {
                    body.append("$")
                    i = after.index(after: i)
                    continue
                }
                let closeEnd = after.index(after: i)
                let rest = after[closeEnd...]
                if body.isEmpty { return nil }
                if rest.first?.isNumber == true { return nil }
                if next.isNumber, body.contains(where: \.isWhitespace), !body.contains(where: { "+-*/^=\\".contains($0) }) { return nil }
                return closeEnd
            }
            body.append(after[i])
            i = after.index(after: i)
        }
        return nil
    }

    /// Where a plain address ends, for the page's links too. A bracket belongs to it when it closes one of its own,
    /// `Swift_(language)`, as on GitHub.
    static func bareURLEnd(_ s: Substring) -> String.Index? {
        let prefixes = ["https://", "http://", "www."]
        guard let prefix = prefixes.first(where: { s.hasPrefix($0) }) else { return nil }
        var i = s.startIndex, open = 0
        while i < s.endIndex {
            let ch = s[i]
            if ch.isWhitespace || ch == "<" || ch == ">" || (ch == ")" && open == 0) { break }
            if ch == "(" { open += 1 } else if ch == ")" { open -= 1 }
            i = s.index(after: i)
        }
        var end = i
        while end > s.startIndex {
            let prev = s.index(before: end)
            if s[prev] == "." || s[prev] == "," || s[prev] == ";" {
                end = prev
            } else {
                break
            }
        }
        guard s.distance(from: s.startIndex, to: end) > prefix.count else { return nil }
        return end
    }

    private static func bareEmailEnd(_ s: Substring) -> String.Index? {
        guard let at = s.firstIndex(where: { !($0.isLetter || $0.isNumber || "._+-".contains($0)) }),
              s[at] == "@", at > s.startIndex else { return nil }
        var i = s.index(after: at)
        let hostStart = i
        while i < s.endIndex, s[i].isLetter || s[i].isNumber || s[i] == "." || s[i] == "-" {
            i = s.index(after: i)
        }
        var end = i
        while end > hostStart, s[s.index(before: end)] == "." {
            end = s.index(before: end)
        }
        let host = s[hostStart..<end]
        guard let dot = host.lastIndex(of: "."), dot > hostStart,
              host.distance(from: host.index(after: dot), to: end) >= 2 else { return nil }
        return end
    }
}
