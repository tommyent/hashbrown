import Foundation

public enum FileKind: Equatable, Sendable {
    case markdown
    case json
    case html
    case yaml
    case csv
    case code(language: String)
    case plain

    public var isMarkdown: Bool {
        if case .markdown = self { return true }
        return false
    }
}

/// Where a JSON file stops being JSON, and why.
public struct JSONProblem: Equatable, Sendable {
    public var line: Int
    public var column: Int
    public var message: String
    public init(line: Int, column: Int, message: String) {
        self.line = line
        self.column = column
        self.message = message
    }
}

public struct PreparedFile: Equatable, Sendable {
    public var text: String
    public var kind: FileKind
    public var highlight: Bool
    public var originalByteCount: Int

    public init(text: String, kind: FileKind, highlight: Bool, originalByteCount: Int) {
        self.text = text
        self.kind = kind
        self.highlight = highlight
        self.originalByteCount = originalByteCount
    }
}

public enum FilePrep {
    public static let plainThreshold = 4 * 1024 * 1024

    public static func prepare(data: Data, filename: String?) -> PreparedFile {
        let kind = detect(filename: filename)
        let highlight = data.count <= plainThreshold && kind != .csv
        let decoded = decode(data)
        switch kind {
        case .json:
            return PreparedFile(text: prettyJSON(decoded) ?? decoded, kind: kind, highlight: highlight, originalByteCount: data.count)
        case .html:
            let leadingBOM = data.starts(with: [0xEF, 0xBB, 0xBF]) && String(data: data, encoding: .utf8) != nil
            return PreparedFile(text: leadingBOM && !decoded.hasPrefix("\u{FEFF}") ? "\u{FEFF}" + decoded : decoded,
                                kind: kind, highlight: highlight, originalByteCount: data.count)
        default:
            return PreparedFile(text: decoded, kind: kind, highlight: highlight, originalByteCount: data.count)
        }
    }

    /// UTF-8 first. Files from older editors are often UTF-16 with a byte-order mark, or Windows-1252.
    /// The app opens anything that isn't UTF-8 read-only, so reading it this way never rewrites it.
    public static func decode(_ data: Data) -> String {
        if let text = String(data: data, encoding: .utf8) { return text }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]), let text = String(data: data, encoding: .utf16) {
            return text
        }
        return String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }

    /// The endings of a Markdown file's name, in lower case.
    public static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "qmd"]

    public static func detect(filename: String?) -> FileKind {
        let ext = (filename as NSString?)?.pathExtension.lowercased() ?? ""
        if markdownExtensions.contains(ext) { return .markdown }
        switch ext {
        case "json":
            return .json
        case "jsonl", "ndjson":
            // JSON Lines, one document a line: as written, with JSON's colours. As a whole it isn't JSON to indent.
            return .code(language: "json")
        case "html", "htm":
            return .html
        case "yaml", "yml":
            return .yaml
        case "csv":
            return .csv
        case "txt", "log", "text", "":
            return filename == nil ? .markdown : .plain
        default:
            if let language = codeLanguage(ext) { return .code(language: language) }
            return .plain
        }
    }

    public static func codeLanguage(_ ext: String) -> String? {
        switch ext {
        case "swift": return "swift"
        case "py": return "python"
        case "js", "mjs", "cjs": return "javascript"
        case "ts", "tsx", "jsx": return "javascript"
        case "go": return "go"
        case "rs": return "rust"
        case "rb": return "ruby"
        case "java", "c", "h", "cpp", "cc", "hpp": return "c"
        case "css": return "css"
        case "html", "htm": return "html"
        case "sh", "zsh", "bash": return "bash"
        case "toml", "ini": return "toml"
        case "xml": return "xml"
        case "sql": return "sql"
        case "json": return "json"
        case "yaml", "yml": return "yaml"
        default: return nil
        }
    }

    /// JSON set out one value to a line, two spaces to a level. Only the space between its tokens changes:
    /// keys stay in the file's order, and every string, escape and number is as the file has it, byte for
    /// byte. Nil for text that isn't JSON, which is then shown as it is.
    ///
    /// JSONSerialization only says whether it's JSON. Writing it back through that (as this did before)
    /// sorted the keys, turned `/` into `\/` and `1.0` into `1`: not what the file says.
    /// shortcut: what counts as JSON is JSONSerialization's word, which may be looser on another macOS;
    /// whatever it lets through still comes out token for token. Write a strict reader if that's ever seen.
    /// Where JSON stops being JSON and the parser's words for why, or nil when it parses. The parser gives a byte
    /// offset; the line and column are counted here in characters, from 1, as the page shows the text.
    public static func jsonProblem(_ text: String) -> JSONProblem? {
        var bytes = Array(text.utf8)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        do {
            _ = try JSONSerialization.jsonObject(with: Data(bytes), options: [.fragmentsAllowed])
            return nil
        } catch let error as NSError {
            let offset = min(max(error.userInfo["NSJSONSerializationErrorIndex"] as? Int ?? bytes.count, 0), bytes.count)
            let lines = String(decoding: bytes[..<offset], as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
            var message = error.userInfo[NSDebugDescriptionErrorKey] as? String ?? "Not valid JSON"
            if let place = message.range(of: " around line") { message = String(message[..<place.lowerBound]) }
            return JSONProblem(line: lines.count, column: (lines.last?.count ?? 0) + 1, message: message)
        }
    }

    public static func prettyJSON(_ text: String) -> String? {
        var bytes = Array(text.utf8)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        guard (try? JSONSerialization.jsonObject(with: Data(bytes), options: [.fragmentsAllowed])) != nil else { return nil }
        let quote = UInt8(ascii: "\""), backslash = UInt8(ascii: "\\"), space = UInt8(ascii: " "), newline = UInt8(ascii: "\n")
        let openBrace = UInt8(ascii: "{"), closeBrace = UInt8(ascii: "}"), openBracket = UInt8(ascii: "["), closeBracket = UInt8(ascii: "]")
        let comma = UInt8(ascii: ","), colon = UInt8(ascii: ":")
        func isSpace(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 10 || byte == 13 }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count + bytes.count / 2)
        var depth = 0
        var at = 0
        let end = bytes.count
        // A comma before a closing bracket isn't JSON, though this macOS's JSONSerialization lets it by.
        var afterComma = false
        func line() {
            out.append(newline)
            out.append(contentsOf: repeatElement(space, count: depth * 2))
        }
        while at < end {
            let byte = bytes[at]
            if isSpace(byte) {
                at += 1
                continue
            }
            if afterComma, byte == closeBrace || byte == closeBracket { return nil }
            afterComma = byte == comma
            if byte == openBrace || byte == openBracket {
                out.append(byte)
                at += 1
                while at < end, isSpace(bytes[at]) { at += 1 }
                // An empty object or array stays together: {} and [].
                if at < end, bytes[at] == (byte == openBrace ? closeBrace : closeBracket) {
                    out.append(bytes[at])
                    at += 1
                } else {
                    depth += 1
                    line()
                }
            } else if byte == closeBrace || byte == closeBracket {
                depth = max(0, depth - 1)
                line()
                out.append(byte)
                at += 1
            } else if byte == comma {
                out.append(byte)
                at += 1
                line()
            } else if byte == colon {
                out.append(byte)
                out.append(space)
                at += 1
            } else if byte == quote {
                // A string, to its closing quote, exactly as written.
                let start = at
                at += 1
                while at < end, bytes[at] != quote { at += bytes[at] == backslash ? 2 : 1 }
                at = min(at + 1, end)
                out.append(contentsOf: bytes[start..<at])
            } else {
                // A number, true, false or null, exactly as written.
                let start = at
                while at < end, !isSpace(bytes[at]), bytes[at] != comma, bytes[at] != closeBrace, bytes[at] != closeBracket, bytes[at] != colon { at += 1 }
                out.append(contentsOf: bytes[start..<at])
            }
        }
        out.append(newline)
        return String(decoding: out, as: UTF8.self)
    }
}

public struct CSVTable: Equatable, Sendable {
    public var rows: [[String]]
    public init(rows: [[String]]) { self.rows = rows }

    public var width: Int { rows.map(\.count).max() ?? 0 }

    public static func parse(_ text: String, delimiter: Character = ",") -> CSVTable {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 2
                        continue
                    }
                    inQuotes = false
                    i += 1
                    continue
                }
                field.append(ch)
                i += 1
                continue
            }
            if ch == "\"" {
                inQuotes = true
                i += 1
                continue
            }
            if ch == delimiter {
                row.append(field)
                field = ""
                i += 1
                continue
            }
            if ch == "\n" {
                row.append(field)
                field = ""
                rows.append(row)
                row = []
                i += 1
                continue
            }
            if ch == "\r" {
                i += 1
                continue
            }
            field.append(ch)
            i += 1
        }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        if rows.last?.allSatisfy(\.isEmpty) == true { rows.removeLast() }
        let width = rows.map(\.count).max() ?? 0
        rows = rows.map { record in
            var record = record
            while record.count < width { record.append("") }
            return record
        }
        return CSVTable(rows: rows)
    }

    public func serialized() -> String {
        rows.map { record in
            record.map(escape).joined(separator: ",")
        }.joined(separator: "\n") + (rows.isEmpty ? "" : "\n")
    }

    private func escape(_ field: String) -> String {
        if field.contains(",") || field.contains("\"") || field.contains("\n") {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }
}
