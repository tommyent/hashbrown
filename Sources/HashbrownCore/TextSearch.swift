import Foundation

public enum TextSearch {
    /// Find's choices: Match Case, and Whole Words (the match has no letter, digit or `_` on either side).
    public struct Options: Equatable, Sendable {
        public var matchCase: Bool
        public var wholeWords: Bool
        public init(matchCase: Bool = false, wholeWords: Bool = false) {
            self.matchCase = matchCase
            self.wholeWords = wholeWords
        }
    }

    /// Every match of `needle` in `text`, in order and without overlaps, as UTF-16 ranges. Case doesn't count
    /// unless the options say so.
    public static func ranges(of needle: String, in text: String, options: Options = Options()) -> [NSRange] {
        guard !needle.isEmpty else { return [] }
        let hay = text as NSString
        var found: [NSRange] = []
        var search = NSRange(location: 0, length: hay.length)
        while search.location < hay.length {
            let match = hay.range(of: needle, options: options.matchCase ? [] : [.caseInsensitive], range: search)
            if match.location == NSNotFound { break }
            if !options.wholeWords || isWhole(match, in: hay) {
                found.append(match)
                let next = match.location + max(match.length, 1)
                search = NSRange(location: next, length: hay.length - next)
            } else {
                // A part of a longer word: look again one character on, so "cat" in "catcat cat" still finds the last.
                let next = match.location + 1
                search = NSRange(location: next, length: hay.length - next)
            }
        }
        return found
    }

    private static func isWhole(_ match: NSRange, in text: NSString) -> Bool {
        func wordy(_ index: Int) -> Bool {
            guard index >= 0, index < text.length else { return false }
            let character = text.rangeOfComposedCharacterSequence(at: index)
            return text.substring(with: character).unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) || $0 == "_" }
        }
        return !wordy(match.location - 1) && !wordy(NSMaxRange(match))
    }
}

/// Search inside files: each line that holds the words, file by file. For the sidebar's Search in Files (⇧⌘F).
public enum ContentSearch {
    public struct Hit: Equatable, Sendable {
        /// Counting from 1.
        public let line: Int
        /// The line, trimmed, or the part of a long one around the match.
        public let text: String
        public init(line: Int, text: String) {
            self.line = line
            self.text = text
        }
    }

    public struct FileHits: Equatable, Sendable {
        public let file: URL
        public let hits: [Hit]
    }

    /// The lines of each file that hold `query` (case doesn't count), in the order the files are given, at most
    /// `limit` lines in all. A file that can't be read is passed over; one that isn't UTF-8 is read as Latin-1.
    public static func search(_ query: String, in files: [URL], limit: Int = 500) -> [FileHits] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        var results: [FileHits] = []
        var left = limit
        for file in files where left > 0 {
            guard let data = try? Data(contentsOf: file),
                  let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { continue }
            var hits: [Hit] = []
            var number = 0
            text.enumerateLines { line, stop in
                number += 1
                guard let match = TextSearch.ranges(of: query, in: line).first else { return }
                hits.append(Hit(line: number, text: snippet(line, around: match)))
                if hits.count >= left { stop = true }
            }
            if !hits.isEmpty {
                results.append(FileHits(file: file, hits: hits))
                left -= hits.count
            }
        }
        return results
    }

    /// The line trimmed, or for a long one the 120 characters or so around the match, with "…" where it's cut.
    static func snippet(_ line: String, around match: NSRange, width: Int = 118) -> String {
        let text = line as NSString
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard (trimmed as NSString).length > width else { return trimmed }
        let start = max(0, min(match.location - (width - match.length) / 2, text.length - width))
        let piece = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: min(width, text.length - start)))
        let cut = text.substring(with: piece).trimmingCharacters(in: .whitespaces)
        return (piece.location > 0 ? "…" : "") + cut + (NSMaxRange(piece) < text.length ? "…" : "")
    }
}
