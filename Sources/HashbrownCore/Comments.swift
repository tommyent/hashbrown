import Foundation

/// One entry in a comment thread: the original comment or a reply to it.
public struct CommentEntry: Equatable, Sendable {
    public var author: String
    public var date: String
    public var text: String

    public init(author: String, date: String, text: String) {
        self.author = author
        self.date = date
        self.text = text
    }
}

/// One comment on a Markdown document.
public struct DocumentComment: Equatable, Identifiable, Sendable {
    public var id: String
    /// Plain visible words between `<!--c:ID-->` and `<!--/c:ID-->`. Nil when the block has lines for this ID
    /// without matching markers in the document.
    public var words: String?
    /// 1-based line number of the opening `<!--c:ID-->` marker in the file. Nil when markers are absent.
    public var line: Int?
    /// Entries for this ID in order (the comment, then any replies). Empty when markers exist without lines in the block.
    public var entries: [CommentEntry]

    public var hasMarkers: Bool { words != nil && line != nil }
    public var hasEntries: Bool { !entries.isEmpty }

    public init(id: String, words: String?, line: Int?, entries: [CommentEntry]) {
        self.id = id
        self.words = words
        self.line = line
        self.entries = entries
    }
}

/// Reads and edits hidden inline comments stored as `<!--c:ID-->…<!--/c:ID-->` markers and a trailing
/// `<!-- hashbrown:comments … -->` HTML comment block.
public enum MarkdownComments {
    public static let blockHeader = "<!-- hashbrown:comments"
    public static let blockFooter = "-->"
    public static let fieldSeparator = " \u{00B7} "
    /// Written straight before an opening comment marker whenever that marker would start a line
    /// (after indentation and list/quote markers), so GitHub parses the line as prose instead of an HTML block.
    public static let lineStartShield = "<span></span>"

    // MARK: - IDs, markers, dates, escaping

    /// Any non-empty run of letters, digits, `-` and `_` is accepted as an ID.
    public static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    /// Parses an exact inline comment marker (`<!--c:ID-->`, `<!--/c:ID-->`, or either preceded by `<span></span>`).
    public static func parseMarker(_ raw: String) -> (id: String, closing: Bool)? {
        guard raw.hasSuffix("-->") else { return nil }
        let body = raw.hasPrefix(lineStartShield) ? Substring(raw.dropFirst(lineStartShield.count)) : Substring(raw)
        if body.hasPrefix("<!--c:") {
            let id = String(body.dropFirst(6).dropLast(3))
            return isValidID(id) ? (id, false) : nil
        }
        if body.hasPrefix("<!--/c:") {
            let id = String(body.dropFirst(7).dropLast(3))
            return isValidID(id) ? (id, true) : nil
        }
        return nil
    }

    public static func isMarker(_ raw: String) -> Bool {
        parseMarker(raw) != nil
    }

    /// True when `line` (after up to 3 leading spaces) begins with an inline comment marker (with or without
    /// `<span></span>`), so `HTMLBlockStart` keeps the line in a paragraph rather than turning it into a raw HTML block.
    public static func isCommentMarkerStart(_ line: String) -> Bool {
        let indent = line.prefix { $0 == " " }.count
        guard indent < 4 else { return false }
        let rest = line.dropFirst(indent)
        let afterShield = rest.hasPrefix(lineStartShield) ? rest.dropFirst(lineStartShield.count) : rest
        guard afterShield.hasPrefix("<!--c:") || afterShield.hasPrefix("<!--/c:"),
              let end = afterShield.range(of: "-->") else { return false }
        return parseMarker(String(rest[..<end.upperBound])) != nil
    }

    /// True when inserting `<!--c:ID-->` at `index` in `text` would place the marker as the first content on its line
    /// (after indentation and any enclosing quote or list markers), where GitHub would read `<!--` as an HTML block.
    public static func needsLineStartShield(at index: String.Index, in text: String) -> Bool {
        var lineStart = index
        while lineStart > text.startIndex {
            let prev = text.index(before: lineStart)
            let ch = text[prev]
            if ch == "\n" || ch == "\r" || ch == "\r\n" { break }
            lineStart = prev
        }
        if lineStart == text.startIndex, lineStart < index, text[lineStart] == "\u{feff}" {
            lineStart = text.index(after: lineStart)
        }
        return isLineStartPrefix(text[lineStart..<index])
    }

    /// True when `prefix` consists solely of indentation and enclosing quote (`>`), list (`- `, `* `, `+ `, `1. `, `1) `),
    /// or footnote definition (`[^label]:`) markers.
    private static func isLineStartPrefix(_ prefix: Substring) -> Bool {
        var rest = prefix
        while true {
            rest = rest.drop { $0 == " " || $0 == "\t" }
            if rest.isEmpty { return true }
            if rest.first == ">" {
                rest = rest.dropFirst()
                if rest.first == " " || rest.first == "\t" { rest = rest.dropFirst() }
                continue
            }
            if rest.hasPrefix("[^"), let close = rest.firstIndex(of: "]") {
                let label = rest[rest.index(rest.startIndex, offsetBy: 2)..<close]
                let afterClose = rest.index(after: close)
                if !label.isEmpty,
                   !label.contains(where: { $0.isWhitespace || $0 == "[" || $0 == "^" }),
                   afterClose < rest.endIndex, rest[afterClose] == ":" {
                    rest = rest[rest.index(after: afterClose)...]
                    continue
                }
            }
            if let ch = rest.first, ch == "-" || ch == "+" || ch == "*" {
                let after = rest.dropFirst()
                if after.first == " " || after.first == "\t" {
                    rest = after.dropFirst()
                    continue
                }
                return false
            }
            var cursor = rest.startIndex
            var digits = 0
            while cursor < rest.endIndex, rest[cursor].isASCII, rest[cursor].isNumber, digits < 10 {
                digits += 1
                cursor = rest.index(after: cursor)
            }
            if digits >= 1, digits <= 9, cursor < rest.endIndex,
               rest[cursor] == "." || rest[cursor] == ")" {
                let afterMark = rest.index(after: cursor)
                if afterMark < rest.endIndex, rest[afterMark] == " " || rest[afterMark] == "\t" {
                    rest = rest[rest.index(after: afterMark)...]
                    continue
                }
            }
            return false
        }
    }

    /// Ensures no bare `<!--c:ID-->` or `<!--/c:ID-->` marker (outside inline code spans) starts a line in serialized
    /// inline Markdown (`paragraph`, `list` item body, or setext `heading`).
    public static func shieldLineStartMarkers(in text: String, shieldFirstLine: Bool = true) -> String {
        guard text.contains("<!--c:") || text.contains("<!--/c:") else { return text }
        var insertPoints: [String.Index] = []
        var lineNumber = 0
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if ch == "\r\n" || ch == "\n" || ch == "\r" {
                lineNumber += 1
                i = text.index(after: i)
                continue
            }
            if ch == "\\" {
                let next = text.index(after: i)
                if next < text.endIndex {
                    let escaped = text[next]
                    if escaped == "\r\n" || escaped == "\n" || escaped == "\r" { lineNumber += 1 }
                    i = text.index(after: next)
                } else {
                    i = text.endIndex
                }
                continue
            }
            if ch == "`" {
                var runEnd = i
                var count = 0
                while runEnd < text.endIndex, text[runEnd] == "`" {
                    count += 1
                    runEnd = text.index(after: runEnd)
                }
                var j = runEnd
                var scanLines = lineNumber
                var closed: (index: String.Index, line: Int)?
                while j < text.endIndex {
                    let c = text[j]
                    if c == "\r\n" || c == "\n" || c == "\r" {
                        scanLines += 1
                        j = text.index(after: j)
                    } else if c == "`" {
                        var closeEnd = j
                        var closeCount = 0
                        while closeEnd < text.endIndex, text[closeEnd] == "`" {
                            closeCount += 1
                            closeEnd = text.index(after: closeEnd)
                        }
                        if closeCount == count {
                            closed = (closeEnd, scanLines)
                            break
                        }
                        j = closeEnd
                    } else {
                        j = text.index(after: j)
                    }
                }
                if let closed {
                    lineNumber = closed.line
                    i = closed.index
                } else {
                    i = runEnd
                }
                continue
            }
            if ch == "<" {
                let slice = text[i...]
                if (slice.hasPrefix("<!--c:") || slice.hasPrefix("<!--/c:")), let end = slice.range(of: "-->") {
                    let raw = String(slice[..<end.upperBound])
                    if !raw.contains("\n") && !raw.contains("\r"),
                       parseMarker(raw) != nil,
                       (lineNumber > 0 || shieldFirstLine),
                       needsLineStartShield(at: i, in: text) {
                        insertPoints.append(i)
                    }
                    i = end.upperBound
                    continue
                }
            }
            i = text.index(after: i)
        }
        guard !insertPoints.isEmpty else { return text }
        var out = text
        for point in insertPoints.reversed() {
            out.insert(contentsOf: lineStartShield, at: point)
        }
        return out
    }

    /// True when `source` is a `<!-- hashbrown:comments … -->` raw HTML block.
    public static func isCommentsBlock(_ source: String) -> Bool {
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= 2 else { return false }
        let first = lines[0]
        let indent = first.prefix { $0 == " " }.count
        guard indent < 4, first.trimmingCharacters(in: .whitespaces) == blockHeader else { return false }
        guard lines[lines.count - 1].trimmingCharacters(in: .whitespaces) == blockFooter else { return false }
        for middle in lines.dropFirst().dropLast() {
            if middle.contains(blockFooter) { return false }
        }
        return true
    }

    /// Escapes comment entry text for single-line storage inside an HTML comment:
    /// `\` -> `\\`, newline -> `\n`, `-->` -> `--\>`, and `--!>`, which ends an HTML comment too, -> `--!\>`.
    public static func escapeText(_ text: String) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var out = ""
        out.reserveCapacity(normalized.count)
        for ch in normalized {
            switch ch {
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            default: out.append(ch)
            }
        }
        return out.replacingOccurrences(of: "-->", with: "--\\>").replacingOccurrences(of: "--!>", with: "--!\\>")
    }

    /// Reverses `escapeText` in a single left-to-right pass.
    public static func unescapeText(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        var i = raw.startIndex
        while i < raw.endIndex {
            let ch = raw[i]
            if ch == "\\" {
                let next = raw.index(after: i)
                if next < raw.endIndex {
                    switch raw[next] {
                    case "\\":
                        out.append("\\")
                        i = raw.index(after: next)
                        continue
                    case "n":
                        out.append("\n")
                        i = raw.index(after: next)
                        continue
                    case ">":
                        out.append(">")
                        i = raw.index(after: next)
                        continue
                    default:
                        break
                    }
                }
            }
            out.append(ch)
            i = raw.index(after: i)
        }
        return out
    }

    /// Formats a local timestamp as `YYYY-MM-DD HH:MM`.
    public static func formatDate(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    /// Validates `YYYY-MM-DD` or `YYYY-MM-DD HH:MM`.
    public static func isValidDate(_ date: String) -> Bool {
        let bytes = Array(date.utf8)
        func digit(_ index: Int) -> Bool { bytes[index] >= 0x30 && bytes[index] <= 0x39 }
        guard bytes.count == 10 || bytes.count == 16 else { return false }
        guard digit(0), digit(1), digit(2), digit(3), bytes[4] == UInt8(ascii: "-"),
              digit(5), digit(6), bytes[7] == UInt8(ascii: "-"), digit(8), digit(9) else { return false }
        if bytes.count == 10 { return true }
        return bytes[10] == UInt8(ascii: " ") && digit(11) && digit(12)
            && bytes[13] == UInt8(ascii: ":") && digit(14) && digit(15)
    }

    /// Parses one entry line (`ID · author · date · text`, split at the first three ` · `).
    public static func parseEntryLine(_ line: String) -> (id: String, entry: CommentEntry)? {
        let clean = line.hasSuffix("\r") ? String(line.dropLast()) : line
        guard let s1 = clean.range(of: fieldSeparator),
              let s2 = clean[s1.upperBound...].range(of: fieldSeparator),
              let s3 = clean[s2.upperBound...].range(of: fieldSeparator) else { return nil }
        let id = String(clean[..<s1.lowerBound])
        let author = String(clean[s1.upperBound..<s2.lowerBound])
        let date = String(clean[s2.upperBound..<s3.lowerBound])
        let text = String(clean[s3.upperBound...])
        guard isValidID(id), !author.trimmingCharacters(in: .whitespaces).isEmpty, isValidDate(date) else { return nil }
        return (id, CommentEntry(author: author, date: date, text: unescapeText(text)))
    }

    /// Formats one entry line for storage inside the comments block.
    public static func formatEntryLine(id: String, author: String, date: String, text: String) -> String {
        let safeAuthor = author
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: fieldSeparator, with: " ")
            .replacingOccurrences(of: "-->", with: "--")
            .replacingOccurrences(of: "--!>", with: "--")
            .trimmingCharacters(in: .whitespaces)
        let finalAuthor = safeAuthor.isEmpty ? "unknown" : safeAuthor
        return "\(id)\(fieldSeparator)\(finalAuthor)\(fieldSeparator)\(date)\(fieldSeparator)\(escapeText(text))"
    }

    /// Generates six random lowercase hex digits not present in `existing`.
    public static func generateID(avoiding existing: Set<String> = []) -> String {
        while true {
            let value = UInt32.random(in: 0..<0x1_000_000)
            let candidate = String(format: "%06x", value)
            if !existing.contains(candidate) { return candidate }
        }
    }

    // MARK: - Reading comments

    /// Every comment in `text`: anchored comments in document order first (including markers without entries),
    /// followed by comments that have entries in the trailing block without matching markers.
    public static func comments(in text: String) -> [DocumentComment] {
        guard text.contains("<!--c:") || text.contains(blockHeader) else { return [] }
        let document = MDDocument.parse(text)
        let lines = lineRanges(in: text)
        let block = commentsBlock(in: text, document: document, lines: lines)
        let markers = scanMarkers(in: text, document: document, lines: lines, commentsBlockID: block?.blockID)
        let plainWords = extractPlainWords(in: document, commentsBlockID: block?.blockID)

        // Pair opening and closing markers, keeping opening-marker document order.
        var openMarkers: [String: (hit: MarkerHit, order: Int)] = [:]
        var nextOrder = 0
        var anchoredPairs: [(order: Int, id: String, words: String, line: Int)] = []
        var anchoredIDs = Set<String>()
        for hit in markers {
            if !hit.closing {
                if openMarkers[hit.id] == nil {
                    openMarkers[hit.id] = (hit, nextOrder)
                    nextOrder += 1
                }
            } else if let open = openMarkers.removeValue(forKey: hit.id), !anchoredIDs.contains(hit.id) {
                let words = plainWords[hit.id] ?? fallbackWords(in: text, from: open.hit.range.upperBound, to: hit.range.lowerBound)
                anchoredIDs.insert(hit.id)
                anchoredPairs.append((open.order, hit.id, words, open.hit.line))
            }
        }
        anchoredPairs.sort { $0.order < $1.order }

        // Gather entries from the trailing comments block.
        var entryOrder: [String] = []
        var entriesByID: [String: [CommentEntry]] = [:]
        if let block {
            for entryLine in block.lines {
                if let parsed = entryLine.parsed {
                    if entriesByID[parsed.id] == nil { entryOrder.append(parsed.id) }
                    entriesByID[parsed.id, default: []].append(parsed.entry)
                }
            }
        }

        var result: [DocumentComment] = []
        var emitted = Set<String>()
        for anchor in anchoredPairs {
            emitted.insert(anchor.id)
            result.append(DocumentComment(id: anchor.id, words: anchor.words, line: anchor.line, entries: entriesByID[anchor.id] ?? []))
        }
        for id in entryOrder where !emitted.contains(id) {
            emitted.insert(id)
            result.append(DocumentComment(id: id, words: nil, line: nil, entries: entriesByID[id] ?? []))
        }
        return result
    }

    /// All comment IDs currently present anywhere in `text` (markers or entries).
    public static func existingIDs(in text: String) -> Set<String> {
        guard text.contains("<!--c:") || text.contains("<!--/c:") || text.contains(blockHeader) else { return [] }
        let document = MDDocument.parse(text)
        let lines = lineRanges(in: text)
        let block = commentsBlock(in: text, document: document, lines: lines)
        var ids = Set(scanMarkers(in: text, document: document, lines: lines, commentsBlockID: block?.blockID).map(\.id))
        if let block {
            for entryLine in block.lines {
                if let parsed = entryLine.parsed { ids.insert(parsed.id) }
            }
        }
        return ids
    }

    // MARK: - Editing comments (byte-preserving)

    /// Wraps `range` (trimmed of leading and trailing whitespace so markers never wrap edge whitespace and
    /// closing markers never start a line) in `<!--c:ID-->` (preceded by `<span></span>` when the opening marker
    /// would be first on its line) and `<!--/c:ID-->`, and adds the entry to the comments block, leaving every
    /// other byte in `text` untouched.
    public static func add(in text: String, range: Range<String.Index>, text commentText: String,
                           author: String = NSUserName(), date: Date = Date(), timeZone: TimeZone = .current,
                           id: String? = nil) -> (text: String, id: String) {
        let chosenID: String
        if let id, isValidID(id) {
            chosenID = id
        } else {
            chosenID = generateID(avoiding: existingIDs(in: text))
        }
        var lower = range.lowerBound
        var upper = range.upperBound
        while lower < upper, text[lower].isWhitespace {
            lower = text.index(after: lower)
        }
        while upper > lower {
            let prev = text.index(before: upper)
            if text[prev].isWhitespace {
                upper = prev
            } else {
                break
            }
        }
        let targetRange = lower < upper ? lower..<upper : range
        let shield = needsLineStartShield(at: targetRange.lowerBound, in: text) ? lineStartShield : ""
        let openTag = shield + "<!--c:\(chosenID)-->"
        let closeTag = "<!--/c:\(chosenID)-->"
        let lineText = formatEntryLine(id: chosenID, author: author, date: formatDate(date, timeZone: timeZone), text: commentText)

        // Apply edits from back to front so earlier indices stay valid.
        var out = appendingEntry(to: text, id: chosenID, formattedLine: lineText)
        let upperOffset = text.distance(from: text.startIndex, to: targetRange.upperBound)
        let lowerOffset = text.distance(from: text.startIndex, to: targetRange.lowerBound)
        let outUpper = out.index(out.startIndex, offsetBy: upperOffset)
        out.insert(contentsOf: closeTag, at: outUpper)
        let outLower = out.index(out.startIndex, offsetBy: lowerOffset)
        out.insert(contentsOf: openTag, at: outLower)
        return (out, chosenID)
    }

    /// Appends a comment entry to `text`'s trailing comments block (creating the block if absent), leaving every
    /// other byte untouched. Used when the caller already placed the markers in the paragraph.
    public static func appendEntry(to text: String, id: String, text commentText: String,
                                   author: String = NSUserName(), date: Date = Date(),
                                   timeZone: TimeZone = .current) -> String {
        let formatted = formatEntryLine(id: id, author: author, date: formatDate(date, timeZone: timeZone), text: commentText)
        return appendingEntry(to: text, id: id, formattedLine: formatted)
    }

    /// Appends a reply to an existing comment `id`. Returns nil when `id` does not exist in `text`.
    public static func reply(in text: String, id: String, text replyText: String,
                             author: String = NSUserName(), date: Date = Date(),
                             timeZone: TimeZone = .current) -> String? {
        guard isValidID(id), existingIDs(in: text).contains(id) else { return nil }
        let formatted = formatEntryLine(id: id, author: author, date: formatDate(date, timeZone: timeZone), text: replyText)
        return appendingEntry(to: text, id: id, formattedLine: formatted)
    }

    /// Removes comment `id`: its markers (outside code/HTML/math) and its entry lines, and removes the trailing
    /// comments block when no non-blank lines remain inside it. Returns nil when `id` does not exist in `text`.
    public static func resolve(in text: String, id: String) -> String? {
        guard isValidID(id), text.contains("<!--c:") || text.contains("<!--/c:") || text.contains(blockHeader) else { return nil }
        let document = MDDocument.parse(text)
        let lines = lineRanges(in: text)
        let block = commentsBlock(in: text, document: document, lines: lines)
        let allMarkers = scanMarkers(in: text, document: document, lines: lines, commentsBlockID: block?.blockID)
        let markers = allMarkers.filter { $0.id == id }
        let matchingBlockLines = block?.lines.filter { $0.parsed?.id == id } ?? []
        guard !markers.isEmpty || !matchingBlockLines.isEmpty else { return nil }

        var removals: [Range<String.Index>] = markers.map { hit in
            // If this line-start marker carries `<span></span>` and the first surviving marker immediately following
            // it has no `<span></span>` of its own, leave `<span></span>` behind so the surviving marker still
            // doesn't start a line.
            if text[hit.range].hasPrefix(lineStartShield),
               needsLineStartShield(at: hit.range.lowerBound, in: text) {
                var runEnd = hit.range.upperBound
                while let nextSame = allMarkers.first(where: { $0.id == id && $0.range.lowerBound == runEnd }) {
                    runEnd = nextSame.range.upperBound
                }
                if allMarkers.contains(where: {
                    $0.id != id
                    && $0.range.lowerBound == runEnd
                    && !text[$0.range].hasPrefix(lineStartShield)
                }) {
                    return text.index(hit.range.lowerBound, offsetBy: lineStartShield.count)..<hit.range.upperBound
                }
            }
            return hit.range
        }
        if let block, !matchingBlockLines.isEmpty {
            let remaining = block.lines.filter { $0.parsed?.id != id }
            if remaining.allSatisfy({ text[$0.line.content].trimmingCharacters(in: .whitespaces).isEmpty }) {
                removals.append(blockRemovalRange(for: block, in: text, document: document, lines: lines))
            } else {
                for entry in matchingBlockLines {
                    removals.append(entry.line.full)
                }
            }
        }
        return removing(removals, from: text)
    }

    /// Returns `text` with every comment marker (outside code/HTML/math) and the trailing comments block removed,
    /// leaving every other byte untouched.
    public static func strippingComments(from text: String) -> String {
        guard text.contains("<!--c:") || text.contains("<!--/c:") || text.contains(blockHeader) else { return text }
        let document = MDDocument.parse(text)
        let lines = lineRanges(in: text)
        let block = commentsBlock(in: text, document: document, lines: lines)
        let markers = scanMarkers(in: text, document: document, lines: lines, commentsBlockID: block?.blockID)
        guard !markers.isEmpty || block != nil else { return text }

        var removals: [Range<String.Index>] = markers.map(\.range)
        if let block {
            removals.append(blockRemovalRange(for: block, in: text, document: document, lines: lines))
        }
        return removing(removals, from: text)
    }

    // MARK: - Internal helpers

    private struct LineRange {
        /// Line characters excluding line-ending characters (and excluding a leading BOM on line 0).
        let content: Range<String.Index>
        /// Full line slice including its trailing line-ending character(s), if any.
        let full: Range<String.Index>
    }

    private struct CommentsBlockInfo {
        let blockID: UUID
        let startLine: Int
        let endLine: Int // exclusive
        let blockRange: Range<String.Index> // start of header line to end of footer line content
        let footerLineStart: String.Index
        let lines: [(line: LineRange, parsed: (id: String, entry: CommentEntry)?)]
    }

    private struct MarkerHit {
        let id: String
        let closing: Bool
        let range: Range<String.Index>
        let line: Int // 1-based
    }

    /// Splits `text` into lines matching `MDDocument.parse`'s exact line numbering while keeping `String.Index` ranges.
    private static func lineRanges(in text: String) -> [LineRange] {
        var result: [LineRange] = []
        var lineStart = text.startIndex
        var contentStart = text.hasPrefix("\u{feff}") ? text.index(after: text.startIndex) : text.startIndex
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if ch == "\r\n" || ch == "\n" || ch == "\r" {
                let next = text.index(after: i)
                result.append(LineRange(content: contentStart..<i, full: lineStart..<next))
                lineStart = next
                contentStart = next
                i = next
            } else {
                i = text.index(after: i)
            }
        }
        result.append(LineRange(content: contentStart..<text.endIndex, full: lineStart..<text.endIndex))
        return result
    }

    private static func lineEnding(of text: String) -> String {
        text.contains("\r\n") ? "\r\n" : "\n"
    }

    private static func commentsBlock(in text: String, document: MDDocument, lines: [LineRange]) -> CommentsBlockInfo? {
        guard let matched = document.blocks.last(where: {
            if case .html(_, let source) = $0 { return isCommentsBlock(source) }
            return false
        }),
              case .html(let id, let source) = matched,
              let meta = document.sources[id],
              meta.line >= 1 else { return nil }
        let startLine = meta.line - 1
        let count = source.split(separator: "\n", omittingEmptySubsequences: false).count
        let endLine = min(startLine + count, lines.count)
        guard endLine - startLine >= 2 else { return nil }
        var bodyLines: [(line: LineRange, parsed: (id: String, entry: CommentEntry)?)] = []
        if endLine - 1 > startLine + 1 {
            for idx in (startLine + 1)..<(endLine - 1) {
                let lr = lines[idx]
                bodyLines.append((lr, parseEntryLine(String(text[lr.content]))))
            }
        }
        let blockRange = lines[startLine].full.lowerBound..<lines[endLine - 1].content.upperBound
        return CommentsBlockInfo(
            blockID: id,
            startLine: startLine,
            endLine: endLine,
            blockRange: blockRange,
            footerLineStart: lines[endLine - 1].full.lowerBound,
            lines: bodyLines
        )
    }

    private static func appendingEntry(to text: String, id: String, formattedLine: String) -> String {
        let eol = lineEnding(of: text)
        let document = MDDocument.parse(text)
        let lines = lineRanges(in: text)
        if let block = commentsBlock(in: text, document: document, lines: lines) {
            let insertAt: String.Index
            if let lastForID = block.lines.last(where: { $0.parsed?.id == id }) {
                insertAt = lastForID.line.full.upperBound
            } else {
                insertAt = block.footerLineStart
            }
            var out = text
            out.insert(contentsOf: formattedLine + eol, at: insertAt)
            return out
        }

        // Create a new trailing block, preserving the file's original trailing newline(s).
        var bodyEnd = text.endIndex
        while bodyEnd > text.startIndex {
            let prev = text.index(before: bodyEnd)
            let ch = text[prev]
            if ch == "\r\n" || ch == "\n" || ch == "\r" {
                bodyEnd = prev
            } else {
                break
            }
        }
        let body = text[..<bodyEnd]
        let trailing = text[bodyEnd...]
        let newBlock = blockHeader + eol + formattedLine + eol + blockFooter
        if body.isEmpty || (body.count == 1 && body.first == "\u{feff}") {
            return String(body) + newBlock + (trailing.isEmpty ? "" : String(trailing))
        }
        return String(body) + eol + eol + newBlock + String(trailing)
    }

    private static func blockRemovalRange(for block: CommentsBlockInfo, in text: String, document: MDDocument, lines: [LineRange]) -> Range<String.Index> {
        if document.blocks.count <= 1 {
            let start = text.hasPrefix("\u{feff}") ? text.index(after: text.startIndex) : text.startIndex
            return start..<text.endIndex
        }
        let hasContentAfter = block.endLine < lines.count
            && lines[block.endLine...].contains { !text[$0.content].allSatisfy(\.isWhitespace) }
        if hasContentAfter {
            let blankBefore = block.startLine >= 1 && text[lines[block.startLine - 1].content].allSatisfy(\.isWhitespace)
            let blankAfter = block.endLine < lines.count && text[lines[block.endLine].content].allSatisfy(\.isWhitespace)
            if blankBefore {
                return lines[block.startLine - 1].full.lowerBound..<lines[block.endLine - 1].full.upperBound
            }
            if blankAfter {
                return lines[block.startLine].full.lowerBound..<lines[block.endLine].full.upperBound
            }
            return lines[block.startLine].full.lowerBound..<lines[block.endLine - 1].full.upperBound
        }
        let cutStart: String.Index
        if block.startLine >= 2 && text[lines[block.startLine - 1].content].allSatisfy(\.isWhitespace) {
            cutStart = lines[block.startLine - 2].content.upperBound
        } else if block.startLine >= 1 {
            cutStart = lines[block.startLine - 1].content.upperBound
        } else {
            cutStart = block.blockRange.lowerBound
        }
        return cutStart..<block.blockRange.upperBound
    }

    private static func removing(_ ranges: [Range<String.Index>], from text: String) -> String {
        guard !ranges.isEmpty else { return text }
        let sorted = ranges.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        for range in sorted {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                if range.upperBound > last.upperBound {
                    merged[merged.count - 1] = last.lowerBound..<range.upperBound
                }
            } else {
                merged.append(range)
            }
        }
        var out = text
        for range in merged.reversed() {
            out.removeSubrange(range)
        }
        return out
    }

    /// Scans non-code/non-HTML/non-math blocks in `text` for inline `<!--c:ID-->` and `<!--/c:ID-->` markers,
    /// skipping fenced code inside quotes/lists and inline code spans.
    private static func scanMarkers(in text: String, document: MDDocument, lines: [LineRange], commentsBlockID: UUID?) -> [MarkerHit] {
        var hits: [MarkerHit] = []
        for block in document.blocks {
            if block.id == commentsBlockID { continue }
            switch block {
            case .code, .math, .rule, .image, .html:
                continue
            case .paragraph, .heading, .list, .quote, .callout, .table:
                break
            }
            guard let meta = document.sources[block.id], meta.line >= 1 else { continue }
            let startLine = meta.line - 1
            let count = meta.raw.split(separator: "\n", omittingEmptySubsequences: false).count
            let endLine = min(startLine + count, lines.count)
            guard startLine < endLine else { continue }

            // Track fenced code blocks that may live inside a quote, callout, or list item, and scan contiguous
            // non-fenced line ranges together so inline code spans wrapping across lines are still skipped.
            var activeFence: (mark: Character, length: Int)?
            var proseStart: Int?
            func flushProse(through endExclusive: Int) {
                guard let start = proseStart, start < endExclusive else { proseStart = nil; return }
                let span = lines[start].content.lowerBound..<lines[endExclusive - 1].content.upperBound
                scanProse(text, range: span, startLine: start + 1, into: &hits)
                proseStart = nil
            }
            var lineIdx = startLine
            while lineIdx < endLine {
                let lr = lines[lineIdx]
                let rawLine = String(text[lr.content])
                let stripped = strippingQuotePrefix(rawLine)
                if let fence = activeFence {
                    if let close = MarkdownParser.fence(stripped), close.mark == fence.mark, close.length >= fence.length, close.bare {
                        activeFence = nil
                    }
                    lineIdx += 1
                    continue
                }
                if let open = MarkdownParser.fence(stripped) {
                    flushProse(through: lineIdx)
                    activeFence = (open.mark, open.length)
                    lineIdx += 1
                    continue
                }
                if proseStart == nil { proseStart = lineIdx }
                lineIdx += 1
            }
            flushProse(through: endLine)
        }
        return hits
    }

    private static func strippingQuotePrefix(_ line: String) -> String {
        var rest = line[...]
        while true {
            let trimmed = rest.drop { $0 == " " }
            guard trimmed.first == ">" else { break }
            rest = trimmed.dropFirst()
            if rest.first == " " { rest = rest.dropFirst() }
        }
        return String(rest)
    }

    private static func scanProse(_ text: String, range: Range<String.Index>, startLine: Int, into hits: inout [MarkerHit]) {
        var lineNumber = startLine
        var i = range.lowerBound
        while i < range.upperBound {
            let ch = text[i]
            if ch == "\r\n" || ch == "\n" || ch == "\r" {
                lineNumber += 1
                i = text.index(after: i)
                continue
            }
            if ch == "\\" {
                let next = text.index(after: i)
                if next < range.upperBound {
                    let escaped = text[next]
                    if escaped == "\r\n" || escaped == "\n" || escaped == "\r" { lineNumber += 1 }
                    i = text.index(after: next)
                } else {
                    i = range.upperBound
                }
                continue
            }
            if ch == "`" {
                // Skip matching inline code span (including one wrapping across lines).
                var runEnd = i
                var count = 0
                while runEnd < range.upperBound, text[runEnd] == "`" {
                    count += 1
                    runEnd = text.index(after: runEnd)
                }
                var j = runEnd
                var scanLines = lineNumber
                var closed: (index: String.Index, line: Int)?
                while j < range.upperBound {
                    let c = text[j]
                    if c == "\r\n" || c == "\n" || c == "\r" {
                        scanLines += 1
                        j = text.index(after: j)
                    } else if c == "`" {
                        var closeEnd = j
                        var closeCount = 0
                        while closeEnd < range.upperBound, text[closeEnd] == "`" {
                            closeCount += 1
                            closeEnd = text.index(after: closeEnd)
                        }
                        if closeCount == count {
                            closed = (closeEnd, scanLines)
                            break
                        }
                        j = closeEnd
                    } else {
                        j = text.index(after: j)
                    }
                }
                if let closed {
                    lineNumber = closed.line
                    i = closed.index
                } else {
                    i = runEnd
                }
                continue
            }
            if ch == "<" {
                let slice = text[i..<range.upperBound]
                if slice.hasPrefix(lineStartShield) {
                    let afterShield = slice.dropFirst(lineStartShield.count)
                    if (afterShield.hasPrefix("<!--c:") || afterShield.hasPrefix("<!--/c:")),
                       let end = afterShield.range(of: "-->") {
                        let raw = String(slice[..<end.upperBound])
                        if !raw.contains("\n") && !raw.contains("\r"), let parsed = parseMarker(raw) {
                            hits.append(MarkerHit(id: parsed.id, closing: parsed.closing, range: i..<end.upperBound, line: lineNumber))
                            i = end.upperBound
                            continue
                        }
                    }
                }
                if (slice.hasPrefix("<!--c:") || slice.hasPrefix("<!--/c:")),
                   let end = slice.range(of: "-->") {
                    let raw = String(slice[..<end.upperBound])
                    if !raw.contains("\n") && !raw.contains("\r"), let parsed = parseMarker(raw) {
                        hits.append(MarkerHit(id: parsed.id, closing: parsed.closing, range: i..<end.upperBound, line: lineNumber))
                        i = end.upperBound
                        continue
                    }
                }
            }
            i = text.index(after: i)
        }
    }

    /// Walks parsed inline trees so commented words are plain text even across formatting or nested comments.
    private static func extractPlainWords(in document: MDDocument, commentsBlockID: UUID?) -> [String: String] {
        var finished: [String: String] = [:]

        func walkInlines(_ list: [MDInline], active: inout [String: String]) {
            for inline in list {
                switch inline {
                case .html(let raw):
                    if let marker = parseMarker(raw) {
                        if marker.closing {
                            if let collected = active.removeValue(forKey: marker.id), finished[marker.id] == nil {
                                finished[marker.id] = collected
                            }
                        } else if active[marker.id] == nil {
                            active[marker.id] = ""
                        }
                    } else if InlineTag(raw)?.name == "br" {
                        for key in active.keys { active[key, default: ""] += "\n" }
                    }
                case .text(let s), .code(let s), .math(let s), .verbatim(let s):
                    for key in active.keys { active[key, default: ""] += s }
                case .softBreak, .hardBreak:
                    for key in active.keys { active[key, default: ""] += "\n" }
                case .emphasis(let inner), .strong(let inner), .strike(let inner):
                    walkInlines(inner, active: &active)
                case .link(let text, _), .reference(let text, _, _, _):
                    walkInlines(text, active: &active)
                case .wiki(let link):
                    for key in active.keys { active[key, default: ""] += link.words }
                case .image(let alt, _):
                    for key in active.keys { active[key, default: ""] += alt }
                case .footnote(let label, _):
                    for key in active.keys { active[key, default: ""] += label }
                case .definition:
                    break
                }
            }
        }

        func walkBlocks(_ blocks: [MDBlock]) {
            for block in blocks {
                if block.id == commentsBlockID { continue }
                switch block {
                case .paragraph(_, let inlines), .heading(_, _, let inlines):
                    var active: [String: String] = [:]
                    walkInlines(inlines, active: &active)
                case .list(_, _, _, let items):
                    for item in items {
                        var active: [String: String] = [:]
                        walkInlines(item.inlines, active: &active)
                        walkBlocks(item.children)
                    }
                case .quote(_, let inner), .callout(_, _, _, let inner):
                    walkBlocks(inner)
                case .table(_, _, let header, let rows):
                    for cell in header {
                        var active: [String: String] = [:]
                        walkInlines(cell.inlines, active: &active)
                    }
                    for row in rows {
                        for cell in row {
                            var active: [String: String] = [:]
                            walkInlines(cell.inlines, active: &active)
                        }
                    }
                case .code, .math, .rule, .image, .html:
                    break
                }
            }
        }

        walkBlocks(document.blocks)
        return finished
    }

    private static func fallbackWords(in text: String, from start: String.Index, to end: String.Index) -> String {
        guard start <= end else { return "" }
        let slice = String(text[start..<end])
        return InlineParser.parse(slice).plain
    }
}

public extension MDDocument {
    /// The `<!-- hashbrown:comments … -->` block (normally last; also found if content was appended after it).
    var commentsBlock: MDBlock? {
        blocks.last {
            if case .html(_, let source) = $0 { return MarkdownComments.isCommentsBlock(source) }
            return false
        }
    }

    /// Blocks drawn on the page (all blocks except any hidden comments block).
    var visibleBlocks: [MDBlock] {
        blocks.filter {
            if case .html(_, let source) = $0 { return !MarkdownComments.isCommentsBlock(source) }
            return true
        }
    }
}
