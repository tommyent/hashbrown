import Foundation

public struct HighlightSpan: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case keyword, type, string, number, comment, plain
        /// A JSON object's key: a string, but not the same colour as the strings it names.
        case key
    }

    public var start: Int
    public var end: Int
    public var kind: Kind

    public init(start: Int, end: Int, kind: Kind) {
        self.start = start
        self.end = end
        self.kind = kind
    }
}

public enum Highlighter {
    public static func highlight(_ text: String, language: String?) -> [HighlightSpan] {
        let lang = language?.lowercased() ?? ""
        if text.utf8.count > FilePrep.plainThreshold { return [] }
        switch lang {
        case "json": return jsonKeys(scan(text, keywords: ["true", "false", "null"], lineComment: nil, blockComment: nil, extra: jsonExtras), in: text)
        case "yaml", "yml", MDBlock.frontMatter: return scan(text, keywords: ["true", "false", "null", "yes", "no"], lineComment: "#", blockComment: nil, extra: yamlExtras)
        case "python", "py": return scan(text, keywords: python, lineComment: "#", blockComment: nil)
        case "swift": return scan(text, keywords: swift, lineComment: "//", blockComment: ("/*", "*/"))
        case "javascript", "js", "ts", "tsx", "jsx": return scan(text, keywords: javascript, lineComment: "//", blockComment: ("/*", "*/"))
        case "go": return scan(text, keywords: go, lineComment: "//", blockComment: ("/*", "*/"))
        case "rust", "rs": return scan(text, keywords: rust, lineComment: "//", blockComment: ("/*", "*/"))
        case "bash", "sh", "zsh", "shell": return scan(text, keywords: bash, lineComment: "#", blockComment: nil)
        case "ruby", "rb": return scan(text, keywords: ruby, lineComment: "#", blockComment: nil)
        case "c", "cpp", "h", "java": return scan(text, keywords: cFamily, lineComment: "//", blockComment: ("/*", "*/"))
        case "css": return scan(text, keywords: [], lineComment: nil, blockComment: ("/*", "*/"))
        case "html", "xml": return scan(text, keywords: [], lineComment: nil, blockComment: ("<!--", "-->"), extra: htmlExtras)
        case "sql": return scan(text, keywords: sql, lineComment: "--", blockComment: ("/*", "*/"))
        case "toml", "ini": return scan(text, keywords: ["true", "false"], lineComment: "#", blockComment: nil)
        case "markdown", "md": return markdown(text)
        default: return scan(text, keywords: [], lineComment: nil, blockComment: nil)
        }
    }

    /// Markdown's own marks, lightly, for the Markdown pane beside the page (B8.8): headings, list and quote
    /// markers, code fences and the code between them, inline code, a link's target, and the marks of bold,
    /// italics and strikethrough. In characters, as the other languages' spans are.
    private static func markdown(_ text: String) -> [HighlightSpan] {
        var spans: [HighlightSpan] = []
        var offset = 0
        var fenced = false
        // "\r\n" is one character, so it's a line's end too.
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
            let chars = Array(line)
            let indent = chars.prefix { $0 == " " }.count
            let body = chars.dropFirst(indent)
            func span(_ from: Int, _ to: Int, _ kind: HighlightSpan.Kind) { spans.append(HighlightSpan(start: offset + from, end: offset + to, kind: kind)) }
            let hashes = body.prefix { $0 == "#" }.count
            if body.starts(with: "```") || body.starts(with: "~~~") {
                span(0, chars.count, .comment)
                fenced.toggle()
            } else if fenced {
                span(0, chars.count, .string)
            } else if (1...6).contains(hashes), body.count == hashes || body.dropFirst(hashes).first == " " {
                span(0, chars.count, .keyword)
            } else {
                // A list item's or a quote's marker; a numbered item's number and its dot.
                var i = indent
                if let first = body.first, "-*+>".contains(first), body.count == 1 || body.dropFirst().first == " " {
                    span(indent, indent + 1, .type)
                    i += 1
                } else if case let digits = body.prefix(while: \.isNumber).count, digits > 0, digits < 10,
                          body.dropFirst(digits).first == "." || body.dropFirst(digits).first == ")" {
                    span(indent, indent + digits + 1, .type)
                    i += digits + 1
                }
                while i < chars.count {
                    let c = chars[i]
                    if c == "`", let close = chars[(i + 1)...].firstIndex(of: "`") {
                        span(i, close + 1, .string)
                        i = close + 1
                        continue
                    }
                    if c == "]", i + 1 < chars.count, chars[i + 1] == "(", let close = chars[(i + 1)...].firstIndex(of: ")") {
                        span(i + 1, close + 1, .number)
                        i = close + 1
                        continue
                    }
                    // `*` and `~` mark wherever they are; `_` only at a word's edge, so snake_case stays text.
                    let edge = i == 0 || i + 1 == chars.count || !chars[i - 1].isLetter || !chars[i + 1].isLetter
                    if c == "*" || c == "~" || (c == "_" && edge) { span(i, i + 1, .comment) }
                    i += 1
                }
            }
            offset += chars.count + 1
        }
        return spans
    }

    private static let python: Set<String> = ["def", "class", "return", "if", "elif", "else", "for", "while", "import", "from", "as", "try", "except", "with", "lambda", "yield", "pass", "break", "continue", "in", "not", "and", "or", "True", "False", "None", "async", "await"]
    private static let swift: Set<String> = ["func", "let", "var", "struct", "class", "enum", "protocol", "import", "return", "if", "else", "guard", "for", "while", "switch", "case", "break", "continue", "in", "true", "false", "nil", "self", "init", "private", "public", "internal", "static", "throws", "async", "await", "try", "catch"]
    private static let javascript: Set<String> = ["function", "const", "let", "var", "return", "if", "else", "for", "while", "class", "import", "export", "from", "new", "this", "true", "false", "null", "undefined", "async", "await", "try", "catch", "throw", "typeof"]
    private static let go: Set<String> = ["func", "package", "import", "return", "if", "else", "for", "range", "var", "const", "type", "struct", "interface", "map", "go", "defer", "nil", "true", "false", "switch", "case"]
    private static let rust: Set<String> = ["fn", "let", "mut", "struct", "enum", "impl", "pub", "use", "return", "if", "else", "for", "while", "loop", "match", "true", "false", "self", "mod", "trait", "where", "async", "await"]
    private static let bash: Set<String> = ["if", "then", "else", "fi", "for", "while", "do", "done", "case", "esac", "in", "function", "return", "echo", "local"]
    private static let ruby: Set<String> = ["def", "end", "class", "module", "if", "else", "elsif", "unless", "while", "do", "return", "true", "false", "nil", "require", "yield"]
    private static let cFamily: Set<String> = ["if", "else", "for", "while", "return", "struct", "class", "public", "private", "int", "void", "bool", "true", "false", "null", "const", "static", "switch", "case", "break", "new", "this"]
    private static let sql: Set<String> = ["select", "from", "where", "and", "or", "insert", "into", "values", "update", "set", "delete", "create", "table", "join", "left", "right", "on", "as", "order", "by", "group", "limit", "null"]

    private static func scan(
        _ text: String,
        keywords: Set<String>,
        lineComment: String?,
        blockComment: (String, String)?,
        extra: ((inout Scanner) -> Bool)? = nil
    ) -> [HighlightSpan] {
        var scanner = Scanner(text: text)
        var spans: [HighlightSpan] = []
        let keywordSet = Set(keywords.map { $0.lowercased() })
        while !scanner.isAtEnd {
            if let extra, extra(&scanner) {
                if let span = scanner.lastSpan { spans.append(span) }
                continue
            }
            if let lineComment, scanner.has(lineComment) {
                let start = scanner.offset
                scanner.skipLine()
                spans.append(HighlightSpan(start: start, end: scanner.offset, kind: .comment))
                continue
            }
            if let blockComment, scanner.has(blockComment.0) {
                let start = scanner.offset
                scanner.advance(blockComment.0.count)
                _ = scanner.seek(blockComment.1)
                spans.append(HighlightSpan(start: start, end: scanner.offset, kind: .comment))
                continue
            }
            let ch = scanner.peek
            if ch == "\"" || ch == "'" {
                let start = scanner.offset
                scanner.consumeString(quote: ch)
                spans.append(HighlightSpan(start: start, end: scanner.offset, kind: .string))
                continue
            }
            if ch.isNumber || (ch == "-" && scanner.peekAhead?.isNumber == true) {
                let start = scanner.offset
                scanner.consumeNumber()
                spans.append(HighlightSpan(start: start, end: scanner.offset, kind: .number))
                continue
            }
            if ch.isLetter || ch == "_" {
                let start = scanner.offset
                let word = scanner.consumeWord()
                if keywordSet.contains(word.lowercased()) {
                    spans.append(HighlightSpan(start: start, end: scanner.offset, kind: .keyword))
                }
                continue
            }
            scanner.advance()
        }
        return spans
    }

    private static func jsonExtras(_ scanner: inout Scanner) -> Bool { false }

    /// A string followed by a colon is an object's key.
    private static func jsonKeys(_ spans: [HighlightSpan], in text: String) -> [HighlightSpan] {
        let characters = Array(text)
        return spans.map { span in
            guard span.kind == .string else { return span }
            var at = span.end
            while at < characters.count, characters[at].isWhitespace { at += 1 }
            guard at < characters.count, characters[at] == ":" else { return span }
            var key = span
            key.kind = .key
            return key
        }
    }

    private static func yamlExtras(_ scanner: inout Scanner) -> Bool {
        if scanner.peek == "#" {
            let start = scanner.offset
            scanner.skipLine()
            scanner.lastSpan = HighlightSpan(start: start, end: scanner.offset, kind: .comment)
            return true
        }
        return false
    }

    private static func htmlExtras(_ scanner: inout Scanner) -> Bool {
        if scanner.peek == "<" {
            let start = scanner.offset
            scanner.advance()
            while !scanner.isAtEnd, scanner.peek != ">" { scanner.advance() }
            if !scanner.isAtEnd { scanner.advance() }
            scanner.lastSpan = HighlightSpan(start: start, end: scanner.offset, kind: .keyword)
            return true
        }
        return false
    }
}

struct Scanner {
    let characters: [Character]
    var offset = 0
    var lastSpan: HighlightSpan?

    init(text: String) { characters = Array(text) }

    var isAtEnd: Bool { offset >= characters.count }
    var peek: Character { isAtEnd ? "\0" : characters[offset] }
    var peekAhead: Character? { offset + 1 < characters.count ? characters[offset + 1] : nil }

    mutating func advance(_ n: Int = 1) { offset = min(characters.count, offset + n) }

    func has(_ prefix: String) -> Bool {
        let prefixChars = Array(prefix)
        guard offset + prefixChars.count <= characters.count else { return false }
        return Array(characters[offset..<(offset + prefixChars.count)]) == prefixChars
    }

    mutating func skipLine() {
        while !isAtEnd, peek != "\n" { advance() }
        if !isAtEnd { advance() }
    }

    mutating func seek(_ token: String) -> Bool {
        let tokenChars = Array(token)
        while offset + tokenChars.count <= characters.count {
            if Array(characters[offset..<(offset + tokenChars.count)]) == tokenChars {
                advance(tokenChars.count)
                return true
            }
            advance()
        }
        offset = characters.count
        return false
    }

    mutating func consumeString(quote: Character) {
        advance()
        while !isAtEnd {
            let ch = peek
            advance()
            if ch == "\\" { if !isAtEnd { advance() }; continue }
            if ch == quote || ch == "\n" { break }
        }
    }

    /// A number, whole: its sign, its digits and fraction, and its exponent (`1e10`, `-1.5E-7`, `1E+10`).
    mutating func consumeNumber() {
        if peek == "-" { advance() }
        while !isAtEnd, peek.isNumber || peek == "." || peek == "_" { advance() }
        // An e is an exponent only when digits follow it, after a sign if there is one: the e of `2em`
        // or of `3else` is the start of a word.
        guard peek == "e" || peek == "E" else { return }
        var digits = offset + 1
        if digits < characters.count, characters[digits] == "+" || characters[digits] == "-" { digits += 1 }
        guard digits < characters.count, characters[digits].isNumber else { return }
        offset = digits
        while !isAtEnd, peek.isNumber || peek == "_" { advance() }
    }

    mutating func consumeWord() -> String {
        let start = offset
        while !isAtEnd, peek.isLetter || peek.isNumber || peek == "_" { advance() }
        return String(characters[start..<offset])
    }
}
