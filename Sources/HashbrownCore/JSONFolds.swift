import Foundation

/// An object or array in indented JSON that can be folded away: opened at the end of one line, closed at the start
/// of a later one. Lines count from 0; ranges are UTF-16, in the text as shown.
public struct JSONFold: Equatable, Sendable {
    public var openLine: Int
    public var closeLine: Int
    /// What folding hides: from the start of the line after the opening one to the end of the closing line, its
    /// line break too (left in, it made a blank line under the folded one).
    public var hidden: NSRange
    /// The closing line's text without its indent ("},"), shown after the opening line while folded.
    public var closing: String

    public init(openLine: Int, closeLine: Int, hidden: NSRange, closing: String) {
        self.openLine = openLine
        self.closeLine = closeLine
        self.hidden = hidden
        self.closing = closing
    }
}

public enum JSONFolds {
    /// The folds of JSON as `FilePrep.prettyJSON` indents it, in the order they open. A string can't hold a line break,
    /// so a line ending in `{` or `[` opens one, and a line starting with `}` or `]` closes the last one open.
    public static func find(in text: String) -> [JSONFold] {
        let source = text as NSString
        var open: [(line: Int, end: Int)] = []
        var folds: [JSONFold] = []
        var line = 0
        var position = 0
        while position < source.length {
            let range = source.lineRange(for: NSRange(location: position, length: 0))
            position = NSMaxRange(range)
            defer { line += 1 }
            var end = NSMaxRange(range)
            while end > range.location, [10, 13].contains(source.character(at: end - 1)) { end -= 1 }
            let content = source.substring(with: NSRange(location: range.location, length: end - range.location)).trimmingCharacters(in: .whitespaces)
            if content.hasPrefix("}") || content.hasPrefix("]"), let opened = open.popLast() {
                folds.append(JSONFold(openLine: opened.line, closeLine: line, hidden: NSRange(location: opened.end, length: NSMaxRange(range) - opened.end), closing: content))
            }
            if content.hasSuffix("{") || content.hasSuffix("[") { open.append((line, NSMaxRange(range))) }
        }
        return folds.sorted { $0.openLine < $1.openLine }
    }

    /// Where each line starts (UTF-16), for line numbers.
    public static func lineStarts(in text: String) -> [Int] {
        let source = text as NSString
        var starts = [0]
        var position = 0
        while position < source.length {
            position = NSMaxRange(source.lineRange(for: NSRange(location: position, length: 0)))
            if position < source.length { starts.append(position) }
        }
        return starts
    }
}
