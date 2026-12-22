import Foundation

public enum MarkdownSerializer {
    public static func serialize(_ blocks: [MDBlock]) -> String {
        blocks.map { serializeBlock($0, indent: "") }.joined(separator: "\n\n")
    }

    /// The document as a file. Untouched blocks keep their original text, and the file keeps its spacing,
    /// line endings and final newline, so an edit changes only what was edited.
    public static func serializeDocument(_ document: MDDocument) -> String {
        documentTextAndRanges(document).text
    }

    /// UTF-16 ranges in the exact file text, for linking a source caret to the rendered block.
    public static func sourceRanges(_ document: MDDocument) -> [UUID: NSRange] {
        documentTextAndRanges(document).ranges
    }

    static func documentTextAndRanges(_ document: MDDocument) -> (text: String, ranges: [UUID: NSRange]) {
        guard !document.blocks.isEmpty else { return ("", [:]) }
        let layout = document.layout
        var out = layout.byteOrderMark ? "\u{feff}" : ""
        var offset = out.utf16.count
        var ranges: [UUID: NSRange] = [:]
        func append(_ text: String) {
            let piece = layout.lineEnding == "\n" ? text : text.replacingOccurrences(of: "\n", with: layout.lineEnding)
            out += piece
            offset += piece.utf16.count
        }
        var previous: (id: UUID, kind: String)?
        for block in document.blocks {
            let fresh = serializeBlock(block, indent: "")
            let source = document.sources[block.id]
            if let previous {
                // The original spacing, if this block still follows the same one. A gap without a blank line
                // is kept only while both blocks are still the kinds they were: a heading turned paragraph
                // would otherwise run into the paragraph under it.
                if let source, source.previous == previous.id,
                   source.gap.filter({ $0 == "\n" }).count > 1 || source.kinds == (previous.kind, block.kindName) {
                    append(source.gap)
                } else {
                    append("\n\n")
                }
            } else if source?.previous == nil, source != nil {
                append(layout.leading)
            }
            let start = offset
            append(source?.canonical == fresh ? source!.raw : fresh)
            ranges[block.id] = NSRange(location: start, length: offset - start)
            previous = (block.id, block.kindName)
        }
        append(layout.trailing)
        return (out, ranges)
    }

    private static func serializeBlock(_ block: MDBlock, indent: String) -> String {
        switch block {
        case .heading(_, let level, let inlines):
            // A `#` heading is one line. A heading with a line break in it stays a heading as setext, underlined,
            // at levels 1 and 2; deeper ones have the break made a space.
            let text = serializeInlines(inlines)
            guard text.contains("\n") else { return String(repeating: "#", count: level) + " " + text }
            if level <= 2 { return MarkdownComments.shieldLineStartMarkers(in: text) + "\n" + String(repeating: level == 1 ? "=" : "-", count: 3) }
            return String(repeating: "#", count: level) + " " + text.replacingOccurrences(of: "\n", with: " ")
        case .paragraph(_, let inlines):
            return MarkdownComments.shieldLineStartMarkers(in: serializeInlines(inlines))
        case .list(_, let ordered, let start, let items):
            return serializeList(items, ordered: ordered, start: start, indent: indent)
        case .quote(_, let blocks):
            return quote(serialize(blocks))
        case .callout(_, let kind, let title, let blocks):
            let body = blocks.isEmpty ? "" : "\n" + serialize(blocks)
            let head = title == kind.title ? "[!\(kind.tag)]" : "[!\(kind.tag)] \(title)"
            return quote(head + body)
        case .code(_, .some(MDBlock.frontMatter), let text):
            return "---\n\(text)\n---"
        case .code(_, let language, let text):
            // Longer than any run of backticks inside, so no line of the code can close the fence.
            let longest = text.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
            let fence = String(repeating: "`", count: max(3, longest + 1))
            let info = language ?? ""
            return "\(fence)\(info)\n\(text)\n\(fence)"
        case .table(_, let align, let header, let rows):
            return serializeTable(align: align, header: header, rows: rows)
        case .image(_, let alt, let url):
            return "![\(escapeAlt(alt))](\(linkDestination(url)))"
        case .math(_, let latex):
            return "$$\n\(latex)\n$$"
        case .rule:
            return "---"
        case .html(_, let source):
            return source
        }
    }

    private static func serializeList(_ items: [MDListItem], ordered: Bool, start: Int, indent: String) -> String {
        items.enumerated().map { offset, item in
            let marker: String
            if ordered {
                // Nine digits at most, or it isn't a list marker. Only the first number counts anyway.
                marker = "\(min(start &+ offset, 999_999_999))."
            } else if let checked = item.checked {
                marker = checked ? "- [x]" : "- [ ]"
            } else {
                marker = "-"
            }
            let text = MarkdownComments.shieldLineStartMarkers(
                in: serializeInlines(item.inlines),
                shieldFirstLine: item.checked == nil
            ).replacingOccurrences(of: "\n", with: "\n\(indent)  ")
            var chunk = "\(indent)\(marker) \(text)"
            if !item.children.isEmpty {
                let nested = item.children.map { child -> String in
                    if case .list(_, let childOrdered, let childStart, let childItems) = child {
                        return serializeList(childItems, ordered: childOrdered, start: childStart, indent: indent + "  ")
                    }
                    return indent + "  " + serializeBlock(child, indent: indent + "  ").replacingOccurrences(of: "\n", with: "\n" + indent + "  ")
                }.joined(separator: "\n")
                chunk += "\n" + nested
            }
            return chunk
        }.joined(separator: "\n")
    }

    private static func quote(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.isEmpty ? ">" : "> \(line)"
        }.joined(separator: "\n")
    }

    private static func serializeTable(align: [Align], header: [MDCell], rows: [[MDCell]]) -> String {
        let width = max(header.count, align.count, rows.map(\.count).max() ?? 0)
        func breakCodeSpans(_ inlines: [MDInline]) -> [MDInline] {
            inlines.flatMap { inline -> [MDInline] in
                switch inline {
                case .code(let value) where value.contains("\n"):
                    return value.components(separatedBy: "\n").enumerated().flatMap { index, part -> [MDInline] in
                        (index == 0 ? [] : [.hardBreak]) + (part.isEmpty ? [] : [.code(part)])
                    }
                case .emphasis(let inner): return [.emphasis(breakCodeSpans(inner))]
                case .strong(let inner): return [.strong(breakCodeSpans(inner))]
                case .strike(let inner): return [.strike(breakCodeSpans(inner))]
                case .link(let text, let url): return [.link(text: breakCodeSpans(text), url: url)]
                case .reference(let text, let label, let url, let written): return [.reference(text: breakCodeSpans(text), label: label, url: url, written: written)]
                default: return [inline]
                }
            }
        }
        func cell(_ inlines: [MDInline]) -> String {
            // Every pipe in a cell is escaped, once: text may already have escaped one.
            var out = ""
            for character in serializeInlines(breakCodeSpans(inlines)).replacingOccurrences(of: "\n", with: "<br>") {
                if character == "|", out.last != "\\" { out.append("\\") }
                out.append(character)
            }
            return out
        }
        func row(_ cells: [MDCell]) -> String {
            if let first = cells.first?.source, cells.count >= first.count,
               cells.prefix(first.count).enumerated().allSatisfy({ column, value in
                   value.source?.row == first.row && value.source?.column == column && value.source?.count == first.count
               }), cells.dropFirst(first.count).allSatisfy({ $0.source == nil && $0.inlines.isEmpty }) {
                let values = cells.prefix(first.count).map { value -> String in
                    guard let source = value.source else { return "" }
                    return value.inlines == source.original ? source.raw : " " + cell(value.inlines) + " "
                }
                return first.prefix + values.joined(separator: "|") + first.suffix
            }
            let originals = cells.compactMap(\.source)
            if let first = originals.first, originals.allSatisfy({ $0.row == first.row }),
               zip(originals, originals.dropFirst()).allSatisfy({ $0.0.column < $0.1.column }) {
                let values = cells.map { value -> String in
                    if let source = value.source, value.inlines == source.original { return source.raw }
                    return " " + cell(value.inlines) + " "
                }
                return first.prefix + values.joined(separator: "|") + first.suffix
            }
            let values = (0..<width).map { index -> String in
                guard cells.indices.contains(index) else { return "" }
                let value = cells[index]
                if let source = value.source, value.inlines == source.original {
                    return source.raw.trimmingCharacters(in: .whitespaces)
                }
                return cell(value.inlines)
            }
            return "| " + values.joined(separator: " | ") + " |"
        }
        let sep = (0..<width).map { index -> String in
            let align = align.indices.contains(index) ? align[index] : .left
            switch align {
            case .left: return "---"
            case .right: return "---:"
            case .center: return ":---:"
            }
        }
        let separator = header.compactMap(\.source).first.flatMap { source in
            source.alignment == align ? source.separator : nil
        } ?? "| " + sep.joined(separator: " | ") + " |"
        var lines = [row(header), separator]
        lines.append(contentsOf: rows.map(row))
        return lines.joined(separator: "\n")
    }

    public static func serializeInlines(_ inlines: [MDInline]) -> String {
        inlines.map(serializeInline).joined()
    }

    private static func serializeInline(_ inline: MDInline) -> String {
        switch inline {
        case .text(let s):
            return escapeText(s)
        case .softBreak, .hardBreak:
            return "\n"
        case .code(let s):
            // Longer than any backtick run inside; a space pads code that starts or ends with a backtick.
            let longest = s.split(whereSeparator: { $0 != "`" }).map(\.count).max() ?? 0
            let fence = String(repeating: "`", count: longest + 1)
            let pad = s.first == "`" || s.last == "`" || (s.count >= 2 && s.first == " " && s.last == " " && s.contains { $0 != " " }) ? " " : ""
            return fence + pad + s + pad + fence
        case .emphasis(let inner):
            return wrap(serializeInlines(inner), in: "*")
        case .strong(let inner):
            if inner.count == 1, case .emphasis(let nested) = inner[0] {
                return wrap(serializeInlines(nested), in: "***")
            }
            return wrap(serializeInlines(inner), in: "**")
        case .strike(let inner):
            return wrap(serializeInlines(inner), in: "~~")
        case .link(let text, let url):
            return "[\(serializeInlines(text))](\(linkDestination(url)))"
        case .wiki(let link): return link.source
        case .reference(let text, let label, _, let written):
            return written ?? "[\(serializeInlines(text))]" + (label.map { "[\($0)]" } ?? "")
        case .definition(let raw), .verbatim(let raw):
            return raw
        case .image(let alt, let url):
            return "![\(escapeAlt(alt))](\(linkDestination(url)))"
        case .math(let latex):
            return "$\(latex)$"
        case .html(let raw):
            return raw
        case .footnote(let label, let definition):
            return "[^\(label)]" + (definition ? ":" : "")
        }
    }

    /// An angle-bracketed destination keeps whitespace and unpaired parentheses inside the address.
    private static func linkDestination(_ url: String) -> String {
        var depth = 0
        for byte in url.utf8 {
            switch byte {
            case UInt8(ascii: "("): depth += 1
            case UInt8(ascii: ")") where depth > 0: depth -= 1
            case UInt8(ascii: ")"), 0x09...0x0D, 0x20: return "<\(url)>"
            default: break
            }
        }
        return depth == 0 ? url : "<\(url)>"
    }

    /// Spaces at a span's edges go outside its markers: `**bold **` isn't bold in Markdown, `**bold** ` is.
    private static func wrap(_ body: String, in marker: String) -> String {
        let lead = body.prefix { $0 == " " || $0 == "\t" }
        let rest = body.dropFirst(lead.count)
        let trail = rest.reversed().prefix { $0 == " " || $0 == "\t" }
        let core = rest.dropLast(trail.count)
        guard !core.isEmpty else { return body }
        return lead + marker + core + marker + String(trail)
    }

    private static func escapeAlt(_ alt: String) -> String {
        alt.replacingOccurrences(of: "]", with: "\\]")
    }

    private static func escapeText(_ text: String) -> String {
        var escaped = ""
        var lineStart = true
        var previous: Character?
        for character in text {
            defer { previous = character }
            // snake_case stays readable: the parser never opens emphasis on an underscore after a letter.
            if character == "_", let previous, previous.isLetter || previous.isNumber {
                escaped.append(character)
                lineStart = false
                continue
            }
            if lineStart {
                if character == "#" || character == ">" || character == "|" {
                    escaped.append("\\")
                }
                lineStart = false
            }
            if character == "\n" {
                escaped.append(character)
                lineStart = true
                continue
            }
            if "\\`*_~$".contains(character) || character == "[" {
                escaped.append("\\")
            }
            escaped.append(character)
        }
        return escaped
    }
}
