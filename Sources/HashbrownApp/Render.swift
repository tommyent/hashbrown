import AppKit

extension MDBlock {
    var plainText: String {
        switch self {
        case .paragraph(_, let inlines), .heading(_, _, let inlines):
            return inlines.plain
        case .quote(_, let blocks), .callout(_, _, _, let blocks):
            return blocks.map(\.plainText).joined(separator: "\n")
        case .code(_, _, let text):
            return text
        case .list(_, _, _, let items):
            return items.map { $0.inlines.plain }.joined(separator: "\n")
        default:
            return ""
        }
    }
}

enum HBKey {
    static let block = NSAttributedString.Key("HBBlock")
    static let kind = NSAttributedString.Key("HBKind")
    static let sep = NSAttributedString.Key("HBSep")
    static let math = NSAttributedString.Key("HBMath")
    static let code = NSAttributedString.Key("HBCode")
    static let marker = NSAttributedString.Key("HBMarker")
    static let level = NSAttributedString.Key("HBLevel")
    static let depth = NSAttributedString.Key("HBDepth")
    static let checked = NSAttributedString.Key("HBChecked")
    static let ordered = NSAttributedString.Key("HBOrdered")
    static let language = NSAttributedString.Key("HBLanguage")
    static let callout = NSAttributedString.Key("HBCallout")
    /// A link's target in text a field shows. Fields paint `.link` in system blue, so they carry this instead.
    static let link = NSAttributedString.Key("HBLink")
    /// Where in a quote the text belongs: the child's index, then its index within a quote inside that, and
    /// so on. The whole quote shares the quote's block id.
    static let part = NSAttributedString.Key("HBPart")
    /// An `InlineImage`, on the alt text the page shows in its place.
    static let image = NSAttributedString.Key("HBImage")
    /// A `FootnoteMark`, on a footnote's label as the page shows it.
    static let footnote = NSAttributedString.Key("HBFootnote")
    /// Text written **bold**. Headings are set semibold throughout, so their weight can't say it.
    static let strong = NSAttributedString.Key("HBStrong")
    /// On typing attributes set for an empty line by a style command, so they wait for the first character.
    static let chosen = NSAttributedString.Key("HBChosen")
    /// On typing attributes when Bold or Italic was picked with nothing selected: the caret's place, where they
    /// wait for the next character.
    static let armed = NSAttributedString.Key("HBArmed")
    /// An `InlineTagMark`, on the characters of an HTML tag in a sentence (`<kbd>`, `</kbd>`, `<br>`). The tag is
    /// in the page's text exactly as written and is saved from there; the layout leaves it out unless the
    /// caret is at its element (HBTextView.showTags).
    static let tag = NSAttributedString.Key("HBTag")
    /// What a tag gave the text inside it, as `TagEffect` bits. Saving reads bold, italic, strikethrough and
    /// links from how the text looks, and these aren't Markdown's to write.
    static let fromTag = NSAttributedString.Key("HBFromTag")
    /// On a character the page shows for a tag and the file doesn't have: the line break after `<br>`, the
    /// picture after `<img>`. Its value is the tag's mark.
    static let shownForTag = NSAttributedString.Key("HBShownForTag")
    static let emptyBlock = NSAttributedString.Key("HBEmptyBlock")
    /// A `ReferenceMark`, on a link written by reference (`[text][label]`), so saving writes it back that way.
    static let reference = NSAttributedString.Key("HBReference")
    /// On a link reference definition's line (`[label]: address`), which is saved exactly as it stands.
    static let definition = NSAttributedString.Key("HBDefinition")
    /// On Markdown the page shows as written (`MDInline.verbatim`), which is saved exactly as it stands.
    static let verbatim = NSAttributedString.Key("HBVerbatim")
}

enum TagEffect {
    static let bold = 1
    static let italic = 2
    static let strike = 4
    static let link = 8
    static let mono = 16
}

/// One HTML tag in a sentence on the page. Each is its own object, so `<b><i>` stays two tags.
final class InlineTagMark: NSObject {
    /// The tag that opens or closes the same element.
    weak var partner: InlineTagMark?
    /// Shown as typed, because the caret is at its element.
    var shown = false
    /// Never left out: the tag of a picture that can't be drawn stays on the page as typed.
    var always = false
    /// An inline comment marker (`<!--c:ID-->` or `<!--/c:ID-->`): never shown as typed, even with the caret at it.
    var commentMarker: (id: String, closing: Bool)?
    var neverShow: Bool { commentMarker != nil }
    /// The text last checked, and whether it was still one whole tag. One that's been typed into until it
    /// isn't a tag shows as the text it now is.
    private var checked: (text: String, whole: Bool)?

    func isTag(_ text: String) -> Bool {
        if checked?.text != text { checked = (text, InlineTag(text) != nil) }
        return checked?.whole ?? false
    }
}

/// One inline image on the page. Each is its own object, so two neighbouring images of the same file stay two.
/// A footnote (`MDInline.footnote`): its label, raised and small, a link to its definition (from a reference)
/// or back to its first reference (from the definition). One object for the run, so it's saved once, as written.
final class FootnoteMark: NSObject {
    let label: String
    let definition: Bool
    init(label: String, definition: Bool) {
        self.label = label
        self.definition = definition
    }

    /// The link the run carries, which `PageController.open` follows.
    var target: String { (definition ? "footnote-back:" : "footnote:") + label }
}

/// A link written by reference: its label as written (none for `[text]`, empty for `[text][]`), its words as saving
/// writes them, the reference as the file has it when that's different (`[_docs_]`), and the address the page found
/// for it. Saving writes the reference back while the link still goes there: as the file has it while its words are
/// as they were, and once they change, with the label the old words were if they named the definition.
final class ReferenceMark: NSObject {
    let label: String?
    let words: String
    let written: String?
    let url: String
    let wiki: WikiLink?
    init(label: String?, words: String, written: String?, url: String, wiki: WikiLink? = nil) {
        self.wiki = wiki
        self.label = label
        self.words = words
        self.written = written
        self.url = url
    }

    convenience init(wiki: WikiLink) {
        self.init(label: nil, words: wiki.words, written: wiki.source, url: wiki.source, wiki: wiki)
    }

    /// Its words as the file has them.
    var writtenWords: String { MarkdownParser.writtenWords(words, label: label, written: written) }

    /// What the page's definitions know it by.
    var key: String { MarkdownParser.referenceKey(words: writtenWords, label: label) }
}

final class InlineImage: NSObject {
    let url: String
    /// With no alt text the page shows the file name; saving writes the alt text back empty.
    let placeholder: String?
    init(url: String, placeholder: String?) {
        self.url = url
        self.placeholder = placeholder
    }
}

@MainActor
enum PageRenderer {
    static func markdown(_ document: MDDocument, theme: HBTheme, zoom: CGFloat, baseURL: URL?, widgets: WidgetFactory) -> NSAttributedString {
        let result = blocks(document.visibleBlocks, theme: theme, zoom: zoom, baseURL: baseURL, widgets: widgets)
        // An empty page is one block break; what's typed there starts a paragraph.
        if result.length == 0 { result.append(separator(theme: theme, zoom: zoom)) }
        return result
    }

    /// Blocks as the page shows them, each followed by its block break.
    static func blocks(_ blocks: [MDBlock], theme: HBTheme, zoom: CGFloat, baseURL: URL?, widgets: WidgetFactory) -> NSMutableAttributedString {
        let result = NSMutableAttributedString()
        for block in blocks {
            let start = result.length
            append(block, to: result, theme: theme, zoom: zoom, baseURL: baseURL, widgets: widgets, quote: false, callout: nil)
            // Even an empty heading or a link with no label needs a range to survive edits elsewhere.
            if result.length == start {
                var attrs = typing(level: 0, quote: false, theme: theme, zoom: zoom)
                if case .heading(_, let level, _) = block { attrs = typing(level: level, quote: false, theme: theme, zoom: zoom) }
                attrs[HBKey.block] = block.id.uuidString
                attrs[HBKey.emptyBlock] = true
                result.append(NSAttributedString(string: "\u{200B}", attributes: attrs))
            }
            result.append(separator(theme: theme, zoom: zoom))
            // The separator closes the block's last paragraph, and TextKit gives the whole paragraph
            // its first character's style, so the gap between blocks has to live on that paragraph.
            var gap = 14 * zoom
            if case .heading = block { gap = 6 * zoom }
            // A code block's gap is its box's margin (codeAttr); spacing here would only pad the box.
            if case .code(_, let language, _) = block, language?.lowercased() != "mermaid" { gap = 0 }
            let last = result.mutableString.paragraphRange(for: NSRange(location: result.length - 1, length: 0))
            result.enumerateAttribute(.paragraphStyle, in: last) { value, range, _ in
                let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
                style.paragraphSpacing = gap
                result.addAttribute(.paragraphStyle, value: style, range: range)
            }
        }
        return result
    }

    /// What text typed into an empty block is styled as: a paragraph, a heading, or a quote's first paragraph.
    static func typing(level: Int, quote: Bool, theme: HBTheme, zoom: CGFloat) -> [NSAttributedString.Key: Any] {
        let size = level == 0 ? Typography.body(zoom) : Typography.heading(level, zoom: zoom)
        var attrs = styled("x", kind: level == 0 ? "paragraph" : "heading", block: UUID().uuidString, theme: theme, size: size, bold: level > 0,
                           italic: false, strike: false, code: false, link: nil, quote: quote, callout: nil, level: level).attributes(at: 0, effectiveRange: nil)
        if quote { attrs[HBKey.part] = [0] }
        return attrs
    }

    static func plain(_ text: String, theme: HBTheme, zoom: CGFloat, mono: Bool, language: String?, highlight: Bool) -> NSAttributedString {
        let size = mono ? Typography.code(zoom) : Typography.body(zoom)
        let font = Typography.font(size, code: mono)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = mono ? 3 : Typography.current.spacing + 1
        let result = NSMutableAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: mono ? theme.codeInk : theme.ink,
            .paragraphStyle: paragraph,
            HBKey.kind: mono ? "codefile" : "plain",
            HBKey.block: "file"
        ])
        if highlight, let language, text.utf8.count < (language == "html" ? 1_000_000 : 350_000) {
            apply(Highlighter.highlight(text, language: language), to: result, text: text, theme: theme)
        }
        return result
    }

    private static func append(_ block: MDBlock, to result: NSMutableAttributedString, theme: HBTheme, zoom: CGFloat, baseURL: URL?, widgets: WidgetFactory, quote: Bool, callout: CalloutKind?) {
        let id = block.id.uuidString
        switch block {
        case .heading(_, let level, let inlines):
            result.append(inlinesAttr(inlines, kind: "heading", block: id, theme: theme, zoom: zoom, size: Typography.heading(level, zoom: zoom), bold: true, quote: quote, callout: callout, level: level, baseURL: baseURL))
        case .paragraph(_, let inlines):
            result.append(inlinesAttr(inlines, kind: "paragraph", block: id, theme: theme, zoom: zoom, size: Typography.body(zoom), bold: false, quote: quote, callout: callout, level: 0, baseURL: baseURL))
        case .code(_, let language, let text):
            if language?.lowercased() == "mermaid" {
                result.append(widgets.mermaid(text, block: block.id, theme: theme, zoom: zoom))
            } else {
                result.append(codeAttr(text, language: language, block: id, theme: theme, zoom: zoom))
            }
        case .table:
            result.append(widgets.table(block, theme: theme, zoom: zoom, baseURL: baseURL))
        case .image(_, let alt, let url):
            result.append(widgets.image(alt: alt, url: url, block: block.id, baseURL: baseURL, theme: theme, zoom: zoom))
        case .math(_, let latex):
            result.append(widgets.displayMath(latex, block: block.id, theme: theme, zoom: zoom))
        case .rule:
            result.append(widgets.rule(block: block.id, theme: theme))
        case .html(_, let source):
            result.append(widgets.html(source, block: block.id, baseURL: baseURL, theme: theme, zoom: zoom))
        case .list(_, let ordered, let start, let items):
            appendList(items, ordered: ordered, start: start, depth: 0, block: id, to: result, theme: theme, zoom: zoom, baseURL: baseURL)
        case .quote(_, let blocks):
            // One run under the quote's id, each child tagged with its path, so the bridge can tell which child
            // changed. A break belongs to the child after it.
            for (index, child) in blocks.enumerated() {
                let piece = NSMutableAttributedString()
                if index > 0 { piece.append(innerBreak(theme: theme, zoom: zoom, block: id)) }
                append(child, to: piece, theme: theme, zoom: zoom, baseURL: baseURL, widgets: widgets, quote: true, callout: nil)
                let whole = NSRange(location: 0, length: piece.length)
                piece.enumerateAttribute(HBKey.part, in: whole) { value, range, _ in
                    piece.addAttribute(HBKey.part, value: [index] + (value as? [Int] ?? []), range: range)
                }
                piece.addAttribute(HBKey.block, value: id, range: whole)
                result.append(piece)
            }
        case .callout(_, let kind, let title, let blocks):
            result.append(widgets.callout(id: block.id, kind: kind, title: title, blocks: blocks, body: calloutBody(blocks, theme: theme, zoom: zoom), theme: theme, zoom: zoom))
        }
    }

    private static func appendList(_ items: [MDListItem], ordered: Bool, start: Int, depth: Int, block: String, to result: NSMutableAttributedString, theme: HBTheme, zoom: CGFloat, baseURL: URL?) {
        for (offset, item) in items.enumerated() {
            if offset > 0 { result.append(innerBreak(theme: theme, zoom: zoom, block: block)) }
            let checked = item.checked.map { $0 ? 1 : 0 } ?? -1
            let line = listPrefix(depth: depth, ordered: ordered, number: start &+ offset, checked: checked, block: block, theme: theme, zoom: zoom)
            let body = inlinesAttr(item.inlines, kind: "list", block: block, theme: theme, zoom: zoom, size: Typography.body(zoom), bold: false, quote: false, callout: nil, level: 0, baseURL: baseURL)
            body.addAttribute(HBKey.depth, value: depth, range: NSRange(location: 0, length: body.length))
            body.addAttribute(HBKey.checked, value: checked, range: NSRange(location: 0, length: body.length))
            body.addAttribute(HBKey.ordered, value: ordered, range: NSRange(location: 0, length: body.length))
            let prefix = line.length
            line.append(body)
            hang(line, after: prefix)
            result.append(line)
            for child in item.children {
                if case .list(_, let childOrdered, let childStart, let nested) = child {
                    result.append(innerBreak(theme: theme, zoom: zoom, block: block))
                    appendList(nested, ordered: childOrdered, start: childStart, depth: depth + 1, block: block, to: result, theme: theme, zoom: zoom, baseURL: baseURL)
                }
            }
        }
    }

    /// The marker at the start of a list item: indent, then a bullet, a number, or a task box.
    /// `HBKey.marker` holds its length so the bridge can strip it when saving.
    static func listPrefix(depth: Int, ordered: Bool, number: Int, checked: Int, block: String, theme: HBTheme, zoom: CGFloat) -> NSMutableAttributedString {
        let marker = checked >= 0 ? "\u{FFFC}  " : ordered ? "\(number).  " : "•  "
        let prefix = String(repeating: "    ", count: depth) + marker
        let line = NSMutableAttributedString(attributedString: text(prefix, kind: "list", block: block, theme: theme, zoom: zoom, size: Typography.body(zoom), color: theme.muted))
        if checked >= 0 {
            let box = (line.string as NSString).range(of: "\u{FFFC}")
            line.addAttribute(.attachment, value: checkbox(checked == 1, theme: theme, size: Typography.body(zoom)), range: box)
        }
        let whole = NSRange(location: 0, length: line.length)
        line.addAttribute(HBKey.marker, value: prefix.count, range: whole)
        line.addAttribute(HBKey.depth, value: depth, range: whole)
        line.addAttribute(HBKey.checked, value: checked, range: whole)
        line.addAttribute(HBKey.ordered, value: ordered, range: whole)
        return line
    }

    /// Lines a list item up under its text, not its bullet: wrapped lines and lines after a break inside it.
    static func hang(_ line: NSMutableAttributedString, after prefix: Int) {
        let indent = line.attributedSubstring(from: NSRange(location: 0, length: min(prefix, line.length))).size().width
        let text = line.string as NSString
        var start = 0
        while start < line.length {
            let paragraph = text.paragraphRange(for: NSRange(location: start, length: 0))
            line.enumerateAttribute(.paragraphStyle, in: paragraph) { value, range, _ in
                let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
                style.headIndent = indent
                style.firstLineHeadIndent = start == 0 ? 0 : indent
                line.addAttribute(.paragraphStyle, value: style, range: range)
            }
            start = NSMaxRange(paragraph)
        }
    }

    static func innerBreak(theme: HBTheme, zoom: CGFloat, block: String) -> NSAttributedString {
        NSAttributedString(string: "\n", attributes: [
            .font: Typography.font(Typography.body(zoom), theme: theme),
            .foregroundColor: theme.ink,
            HBKey.block: block,
            HBKey.kind: "list"
        ])
    }

    /// A drawn task box sized to the body text and centered on its capitals. VoiceOver reads its state.
    static func checkbox(_ checked: Bool, theme: HBTheme, size: CGFloat) -> NSTextAttachment {
        let config = NSImage.SymbolConfiguration(pointSize: size * 0.95, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: checked ? [theme.paper, theme.accent] : [theme.muted]))
        let symbol = NSImage(systemSymbolName: checked ? "checkmark.square.fill" : "square", accessibilityDescription: nil)?
            .withSymbolConfiguration(config) ?? NSImage()
        // Drawn into a plain image so the palette color survives; text attachments ignore symbol tinting.
        let image = NSImage(size: symbol.size, flipped: false) { rect in
            symbol.draw(in: rect)
            return true
        }
        image.accessibilityDescription = checked ? "Done" : "Not done"
        let attachment = NSTextAttachment()
        attachment.image = image
        let capHeight = Typography.font(size, theme: theme).capHeight
        attachment.bounds = CGRect(x: 0, y: (capHeight - symbol.size.height) / 2, width: symbol.size.width, height: symbol.size.height)
        return attachment
    }

    /// A table cell's inline Markdown as styled text, links included.
    static func cellText(_ inlines: [MDInline], header: Bool, alignment: NSTextAlignment, theme: HBTheme, zoom: CGFloat, baseURL: URL? = nil) -> NSAttributedString {
        let text = inlinesAttr(inlines, kind: "cell", block: "", theme: theme, zoom: zoom, size: Typography.body(zoom), bold: header, quote: false, callout: nil, level: 0)
        // A picture in a cell is shown, where it can be had at once: a file by the page, or a web picture
        // already fetched. Anything else keeps its alt text. The cell's Markdown is what's edited and saved,
        // so this is only how it looks.
        var pictures: [(range: NSRange, image: NSImage)] = []
        text.enumerateAttribute(HBKey.image, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let inline = value as? InlineImage else { return }
            let web = inline.url.hasPrefix("http://") || inline.url.hasPrefix("https://")
            let image = web
                ? URL(string: inline.url).flatMap { ImageBlockView.cache.object(forKey: $0 as NSURL) }
                : baseURL.flatMap { NSImage(contentsOf: URL(fileURLWithPath: inline.url.removingPercentEncoding ?? inline.url, relativeTo: $0).standardizedFileURL) }
            if let image, image.size.width > 0 { pictures.append((range, image)) }
        }
        for (range, image) in pictures.reversed() {
            // A thumbnail's size at most, so a row of them fits the page.
            let scale = min(1, 220 * zoom / image.size.width)
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(x: 0, y: 0, width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
            let piece = NSMutableAttributedString(attachment: attachment)
            piece.addAttributes(text.attributes(at: range.location, effectiveRange: nil).filter { $0.key != .attachment }, range: NSRange(location: 0, length: piece.length))
            text.replaceCharacters(in: range, with: piece)
        }
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byWordWrapping
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        return text
    }

    /// A callout's body with each paragraph's inlines styled, links included. Other blocks show as their text.
    static func calloutBody(_ blocks: [MDBlock], theme: HBTheme, zoom: CGFloat) -> NSAttributedString {
        let plain: [NSAttributedString.Key: Any] = [.font: Typography.font(Typography.body(zoom), theme: theme), .foregroundColor: theme.ink]
        let body = NSMutableAttributedString()
        for block in blocks {
            if body.length > 0 { body.append(NSAttributedString(string: "\n", attributes: plain)) }
            if case .paragraph(_, let inlines) = block {
                body.append(inlinesAttr(inlines, kind: "callout", block: "", theme: theme, zoom: zoom, size: Typography.body(zoom), bold: false, quote: false, callout: nil, level: 0))
            } else {
                body.append(NSAttributedString(string: block.plainText, attributes: plain))
            }
        }
        let style = NSMutableParagraphStyle()
        style.lineSpacing = max(0, Typography.current.spacing - 1)
        body.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: body.length))
        return body
    }

    private static func inlinesAttr(_ inlines: [MDInline], kind: String, block: String, theme: HBTheme, zoom: CGFloat, size: CGFloat, bold: Bool, quote: Bool, callout: CalloutKind?, level: Int, baseURL: URL? = nil) -> NSMutableAttributedString {
        let result = NSMutableAttributedString()
        // HTML tags in the sentence (MDInline.html). On the page each is kept in the text, to be saved as
        // written; a table's cell or a callout only shows its text, so there the tags are left out.
        let onPage = kind != "cell" && kind != "callout"
        var tags = InlineTagState()
        var open: [InlineTagMark] = []
        /// Text as Markdown styles it, with what the open tags add. What they add is marked (HBKey.fromTag)
        /// wherever saving would otherwise read it as Markdown's.
        func piece(_ value: String, bold: Bool, italic: Bool, strike: Bool, code: Bool, link: String?) -> NSAttributedString {
            let plain = code || tags.depth == 0
            let text = NSMutableAttributedString(attributedString: styled(
                value, kind: kind, block: block, theme: theme, size: code ? size * 0.86 : size, bold: !code && (bold || tags.bold), italic: !code && (italic || tags.italic),
                strike: strike || tags.strike, code: code, link: link ?? tags.link, quote: quote, callout: callout, level: level))
            guard tags.depth > 0, text.length > 0 else { return text }
            let whole = NSRange(location: 0, length: text.length)
            var added = 0
            if tags.bold, !bold, !code { added |= TagEffect.bold }
            if tags.italic, !italic, !code { added |= TagEffect.italic }
            if tags.strike, !strike { added |= TagEffect.strike }
            if tags.link != nil, link == nil { added |= TagEffect.link }
            if tags.code || tags.key { added |= TagEffect.mono }
            if added != 0 { text.addAttribute(HBKey.fromTag, value: added, range: whole) }
            guard !plain, var font = text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont else { return text }
            if tags.code || tags.key {
                // The same weight and slant in a fixed-width face, where there is one: saving reads them back.
                let traits = NSFontManager.shared.traits(of: font).intersection([.boldFontMask, .italicFontMask])
                font = Typography.font(size * 0.86, bold: traits.contains(.boldFontMask), italic: traits.contains(.italicFontMask), code: true)
                text.addAttribute(.backgroundColor, value: theme.codeBackground, range: whole)
                if link == nil, tags.link == nil { text.addAttribute(.foregroundColor, value: theme.codeInk, range: whole) }
            }
            if tags.script != 0 {
                font = NSFontManager.shared.convert(font, toSize: font.pointSize * 0.75)
                text.addAttribute(.baselineOffset, value: size * (tags.script > 0 ? 0.35 : -0.15), range: whole)
            }
            text.addAttribute(.font, value: font, range: whole)
            if tags.underline { text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: whole) }
            return text
        }
        func visit(_ inlines: [MDInline], bold: Bool, italic: Bool, strike: Bool, link: String?) {
            for inline in inlines {
                switch inline {
                case .text(let value):
                    result.append(piece(value, bold: bold, italic: italic, strike: strike, code: false, link: link))
                case .code(let value):
                    result.append(piece(value, bold: false, italic: false, strike: strike, code: true, link: link))
                case .html(let raw):
                    guard let tag = InlineTag(raw) else {
                        result.append(piece(raw, bold: bold, italic: italic, strike: strike, code: false, link: link))
                        continue
                    }
                    let before = tags.depth
                    let effect = tags.take(tag)
                    guard onPage else {
                        switch effect {
                        case .none: break
                        case .lineBreak: visit([.hardBreak], bold: bold, italic: italic, strike: strike, link: link)
                        case .picture(let picture): visit([.image(alt: picture.alt, url: picture.source)], bold: bold, italic: italic, strike: strike, link: link ?? picture.link)
                        }
                        continue
                    }
                    // The tag itself, in the text as written and styled as the Markdown around it is.
                    let mark = InlineTagMark()
                    mark.commentMarker = MarkdownComments.parseMarker(raw)
                    if tags.depth > before {
                        open.append(mark)
                    } else if tags.depth < before, open.indices.contains(tags.depth) {
                        mark.partner = open[tags.depth]
                        open[tags.depth].partner = mark
                        open.removeSubrange(tags.depth...)
                    }
                    let base = styled(raw, kind: kind, block: block, theme: theme, size: size, bold: bold, italic: italic, strike: strike, code: false, link: link, quote: quote, callout: callout, level: level)
                    let written = NSMutableAttributedString(attributedString: base)
                    written.addAttributes([HBKey.tag: mark, .foregroundColor: theme.muted], range: NSRange(location: 0, length: written.length))
                    result.append(written)
                    // What the page shows for it that the file doesn't have.
                    var shown: NSMutableAttributedString?
                    switch effect {
                    case .none: break
                    case .lineBreak: shown = NSMutableAttributedString(string: "\n", attributes: base.attributes(at: 0, effectiveRange: nil))
                    case .picture(let picture):
                        guard let image = HTMLPictureView.ready(picture.source, baseURL: baseURL) else { mark.always = true; break }
                        let attachment = NSTextAttachment()
                        attachment.image = image
                        attachment.bounds = CGRect(origin: .zero, size: HTMLPictureView.size(of: picture, image: image, zoom: zoom, within: HBMetrics.measure(zoom) - 40))
                        shown = NSMutableAttributedString(attachment: attachment)
                        shown?.addAttributes(base.attributes(at: 0, effectiveRange: nil), range: NSRange(location: 0, length: 1))
                        if let target = picture.link ?? link { shown?.addAttribute(.link, value: target, range: NSRange(location: 0, length: 1)) }
                    }
                    if let shown {
                        shown.addAttribute(HBKey.shownForTag, value: mark, range: NSRange(location: 0, length: shown.length))
                        result.append(shown)
                    }
                case .softBreak, .hardBreak:
                    result.append(styled("\n", kind: kind, block: block, theme: theme, size: size, bold: bold, italic: italic, strike: false, code: false, link: nil, quote: quote, callout: callout, level: level))
                case .emphasis(let inner):
                    visit(inner, bold: bold, italic: true, strike: strike, link: link)
                case .strong(let inner):
                    let start = result.length
                    visit(inner, bold: true, italic: italic, strike: strike, link: link)
                    result.addAttribute(HBKey.strong, value: true, range: NSRange(location: start, length: result.length - start))
                case .strike(let inner):
                    visit(inner, bold: bold, italic: italic, strike: true, link: link)
                case .link(let text, let url):
                    visit(text, bold: bold, italic: italic, strike: strike, link: url)
                case .wiki(let wiki):
                    let start = result.length
                    visit([.text(wiki.words)], bold: bold, italic: italic, strike: strike, link: wiki.source)
                    result.addAttribute(HBKey.reference, value: ReferenceMark(wiki: wiki),
                                        range: NSRange(location: start, length: result.length - start))
                case .reference(let text, let label, let url, let written):
                    let start = result.length
                    visit(text, bold: bold, italic: italic, strike: strike, link: url)
                    result.addAttribute(HBKey.reference, value: ReferenceMark(label: label, words: MarkdownSerializer.serializeInlines(text), written: written, url: url),
                                        range: NSRange(location: start, length: result.length - start))
                case .definition(let raw):
                    let line = NSMutableAttributedString(attributedString: piece(raw, bold: false, italic: false, strike: false, code: false, link: nil))
                    line.addAttributes([HBKey.definition: true, .foregroundColor: theme.muted], range: NSRange(location: 0, length: line.length))
                    result.append(line)
                case .verbatim(let raw):
                    let written = NSMutableAttributedString(attributedString: piece(raw, bold: bold, italic: italic, strike: strike, code: false, link: link))
                    written.addAttribute(HBKey.verbatim, value: true, range: NSRange(location: 0, length: written.length))
                    result.append(written)
                case .image(let alt, let url):
                    let start = result.length
                    // With no alt text, the file name stands in, so the image has text to carry it.
                    let placeholder = alt.isEmpty ? (URL(string: url)?.lastPathComponent ?? url) : nil
                    visit([.text(placeholder ?? alt)], bold: bold, italic: italic, strike: strike, link: link)
                    let image = InlineImage(url: url, placeholder: placeholder)
                    result.addAttribute(HBKey.image, value: image, range: NSRange(location: start, length: result.length - start))
                case .footnote(let label, let definition):
                    let mark = FootnoteMark(label: label, definition: definition)
                    let run = NSMutableAttributedString(attributedString: piece(label, bold: false, italic: false, strike: false, code: false, link: nil))
                    run.addAttributes([HBKey.footnote: mark, .link: mark.target, .baselineOffset: size * 0.35,
                                       .font: NSFont.systemFont(ofSize: size * 0.72, weight: .medium)], range: NSRange(location: 0, length: run.length))
                    result.append(run)
                case .math(let latex):
                    let image = MathRenderer.image(latex: latex, fontSize: size, color: theme.ink, display: false)
                    let attachment = NSTextAttachment()
                    attachment.image = image
                    // The formula's baseline on the line's (MathRenderer marks it): a subscript hangs below it.
                    let y = -image.alignmentRect.minY
                    attachment.bounds = CGRect(x: 0, y: y, width: image.size.width, height: image.size.height)
                    let piece = NSMutableAttributedString(attachment: attachment)
                    piece.addAttributes([
                        HBKey.block: block, HBKey.kind: kind, HBKey.math: latex, .foregroundColor: theme.ink
                    ], range: NSRange(location: 0, length: piece.length))
                    result.append(piece)
                }
            }
        }
        visit(inlines, bold: bold, italic: false, strike: false, link: nil)
        if result.length == 0 {
            result.append(styled("", kind: kind, block: block, theme: theme, size: size, bold: bold, italic: false, strike: false, code: false, link: nil, quote: quote, callout: callout, level: level))
        }
        return result
    }

    private static func styled(_ string: String, kind: String, block: String, theme: HBTheme, size: CGFloat, bold: Bool, italic: Bool, strike: Bool, code: Bool, link: String?, quote: Bool, callout: CalloutKind?, level: Int) -> NSAttributedString {
        let font = Typography.font(size, level: level, bold: bold, italic: italic, code: code, list: kind == "list", theme: theme)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = kind == "heading" ? 2 : Typography.current.spacing
        paragraph.paragraphSpacing = kind == "heading" ? 8 : 2
        paragraph.paragraphSpacingBefore = kind == "heading" ? size * 0.5 : 0
        paragraph.headIndent = quote || callout != nil ? 16 : 0
        paragraph.firstLineHeadIndent = paragraph.headIndent
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: link != nil ? theme.link : Typography.current.color(level, theme: theme),
            .paragraphStyle: paragraph,
            HBKey.block: block,
            HBKey.kind: kind,
            HBKey.level: level
        ]
        if strike { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if code {
            attributes[HBKey.code] = true
            attributes[.backgroundColor] = theme.codeBackground
            attributes[.foregroundColor] = theme.codeInk
        }
        if let link {
            attributes[.link] = link
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        if let callout {
            attributes[HBKey.callout] = callout.rawValue
        }
        return NSAttributedString(string: string, attributes: attributes)
    }

    /// A zero-width space: an empty code block's only character.
    nonisolated static let emptyCode = "\u{200B}"

    private static func codeAttr(_ text: String, language: String?, block: String, theme: HBTheme, zoom: CGFloat) -> NSAttributedString {
        let size = Typography.code(zoom)
        // One text block for the whole snippet, so the background is a single box rather than a ragged edge per line.
        let box = CodeBox()
        box.backgroundColor = theme.codeBackground
        box.setContentWidth(100, type: .percentageValueType)
        box.setWidth(12 * zoom, type: .absoluteValueType, for: .padding)
        // The gap to the next block: a paragraph's own spacing lands inside the box.
        box.setWidth(14 * zoom, type: .absoluteValueType, for: .margin, edge: .maxY)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacingBefore = 6
        paragraph.textBlocks = [box]
        // An empty block needs a character to carry its box; the bridge drops it again (emptyCode).
        let value = text.isEmpty ? emptyCode : text
        let result = NSMutableAttributedString(string: value, attributes: [
            .font: Typography.font(size, code: true),
            .foregroundColor: theme.codeInk,
            .paragraphStyle: paragraph,
            HBKey.block: block,
            HBKey.kind: "code",
            HBKey.language: language ?? ""
        ])
        if value.utf8.count < 200_000, let language {
            apply(Highlighter.highlight(value, language: language), to: result, text: value, theme: theme)
        }
        return result
    }

    static func apply(_ spans: [HighlightSpan], to result: NSMutableAttributedString, text: String, theme: HBTheme) {
        var offsets = [0]
        offsets.reserveCapacity(text.count + 1)
        for character in text {
            let units = character.unicodeScalars.reduce(0) { $0 + ($1.value > 0xFFFF ? 2 : 1) }
            offsets.append(offsets[offsets.count - 1] + units)
        }
        for span in spans {
            guard span.start >= 0, span.end >= span.start, span.end < offsets.count else { continue }
            let range = NSRange(location: offsets[span.start], length: offsets[span.end] - offsets[span.start])
            guard NSMaxRange(range) <= result.length else { continue }
            result.addAttribute(.foregroundColor, value: theme.color(for: span.kind), range: range)
        }
    }

    private static func text(_ string: String, kind: String, block: String, theme: HBTheme, zoom: CGFloat, size: CGFloat, bold: Bool = false, color: NSColor? = nil, callout: CalloutKind? = nil) -> NSAttributedString {
        let value = NSMutableAttributedString(attributedString: styled(string, kind: kind, block: block, theme: theme, size: size, bold: bold, italic: false, strike: false, code: false, link: nil, quote: false, callout: callout, level: 0))
        if let color, value.length > 0 {
            value.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: value.length))
        }
        return value
    }

    static func separator(theme: HBTheme, zoom: CGFloat) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = 10 * zoom
        return NSAttributedString(string: "\n", attributes: [
            .font: Typography.font(Typography.body(zoom), theme: theme),
            .foregroundColor: theme.ink,
            .paragraphStyle: paragraph,
            HBKey.sep: true,
            HBKey.kind: "sep"
        ])
    }

}

enum MarkdownBridge {
    /// A fallback face (notably emoji) can lose the bold font trait inside a strong span.
    static func traits(_ attrs: [NSAttributedString.Key: Any]) -> NSFontTraitMask {
        var traits = (attrs[.font] as? NSFont).map { NSFontManager.shared.traits(of: $0) } ?? []
        if attrs[HBKey.strong] as? Bool == true { traits.insert(.boldFontMask) }
        return traits
    }

    /// The page as last read: each block's id and range, in order, and its text and styles by id. A block whose
    /// text and styles still match is kept exactly as it was, so saving writes it back as the author wrote it.
    /// Only blocks that changed are rebuilt.
    struct Shown {
        var order: [(id: String, range: NSRange)] = []
        var runs: [String: NSAttributedString] = [:]
        // The bridge can't infer every original Markdown construct from its rendered styles.
        var originals: [String: (run: NSAttributedString, block: MDBlock)] = [:]

        /// Empty editing lines have no Markdown block. Keep their offsets so AppKit's typing undo ranges still fit.
        @MainActor
        func keepingEmptyLines(in rendered: NSAttributedString, matching storage: NSTextStorage,
                               theme: HBTheme, zoom: CGFloat) -> NSAttributedString? {
            guard !order.isEmpty else { return nil }
            let result = NSMutableAttributedString()
            let line = PageRenderer.separator(theme: theme, zoom: zoom)
            var start = 0
            for (_, range) in order {
                // Each freshly rendered block has one closing separator, even at the end of the page.
                let end = start + range.length
                guard end < rendered.length, rendered.attribute(HBKey.sep, at: end, effectiveRange: nil) as? Bool == true,
                      range.location >= result.length, NSMaxRange(range) <= storage.length else { return nil }
                while result.length < range.location { result.append(line) }
                let closes = NSMaxRange(range) < storage.length
                result.append(rendered.attributedSubstring(from: NSRange(location: start, length: range.length + (closes ? 1 : 0))))
                start = end + 1
            }
            guard start == rendered.length else { return nil }
            while result.length < storage.length { result.append(line) }
            return result.string.utf16.elementsEqual(storage.string.utf16) ? result : nil
        }
    }

    /// One change since the page was last read: where, how many characters went, and how many came.
    struct Edit {
        var location: Int
        var removed: Int
        var added: Int
    }

    static func shown(in storage: NSAttributedString) -> Shown {
        var shown = Shown()
        forEachBlock(in: storage, range: NSRange(location: 0, length: storage.length)) { id, range in
            guard let id else { return }
            shown.order.append((id, range))
            if shown.runs[id] == nil { shown.runs[id] = storage.attributedSubstring(from: range) }
        }
        return shown
    }

    /// The document the page shows now. With the one `edit` since the last read, only the blocks around it are
    /// read again; the rest are as they were, which keeps typing quick in long documents.
    /// `archive` holds blocks the page has shown before or is about to: a table deleted and brought back by Undo,
    /// or one just inserted, is on the page as a view, and only its block says what to save for it.
    static func document(from storage: NSAttributedString, previous: MDDocument, shown: inout Shown, edit: Edit? = nil, archive: [String: MDBlock] = [:]) -> MDDocument {
        let known = archive.merging(previous.blocks.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { _, current in current })
        var blocks: [MDBlock] = []
        var next = Shown()
        next.originals = shown.originals
        var taken = Set<String>()
        let before = shown

        func keep(_ id: String, _ range: NSRange) {
            blocks.append(known[id]!)
            next.order.append((id, range))
            next.runs[id] = before.runs[id]
        }

        func read(_ region: NSRange) {
            forEachBlock(in: storage, range: region) { id, range in
                let run = storage.attributedSubstring(from: range)
                // An id met twice (a block split around pasted text, say) starts a new block, never a duplicate.
                let fresh = id == nil || taken.contains(id!) || UUID(uuidString: id!) == nil
                let old = fresh ? nil : known[id!]
                let kind = storage.attribute(HBKey.kind, at: range.location, effectiveRange: nil) as? String
                let block: MDBlock?
                if let old, kind == "widget" || before.runs[id!]?.isEqual(to: run) == true {
                    block = old
                } else if !fresh, let original = before.originals[id!], original.run.isEqual(to: run) {
                    block = original.block
                } else {
                    // A quote's attachment can keep the same run while its source editor changes the block.
                    if let old, let id, let original = before.runs[id], before.originals[id] == nil,
                       previous.sources[old.id] != nil, old.kindName != "quote" || !original.containsAttachments {
                        next.originals[id] = (original, old)
                    }
                    block = rebuild(storage, range: range, id: fresh ? UUID() : UUID(uuidString: id!)!, previous: old, shown: fresh ? nil : before.runs[id!])
                }
                guard let block else { return }
                let key = block.id.uuidString
                blocks.append(block)
                taken.insert(key)
                next.order.append((key, range))
                next.runs[key] = run
            }
        }

        if let edit, let (head, region, tail) = untouched(around: edit, in: before.order, storage: storage),
           (head + tail).allSatisfy({ known[$0.id] != nil && before.runs[$0.id] != nil }) {
            taken = Set((head + tail).map(\.id))
            head.forEach { keep($0.id, $0.range) }
            read(region)
            tail.forEach { keep($0.id, $0.range) }
        } else {
            read(NSRange(location: 0, length: storage.length))
        }
        shown = next
        if let trailingComments = previous.commentsBlock {
            blocks.append(trailingComments)
        }
        return MDDocument(blocks: blocks, sources: previous.sources, layout: previous.layout)
    }

    /// The blocks an edit can't have touched, before and after it, and the stretch between them to read again.
    /// A block right next to the edit counts as touched: deleting the break between two blocks joins them.
    /// Nil if the page doesn't line up with what was last read, and all of it has to be read.
    private static func untouched(around edit: Edit, in order: [(id: String, range: NSRange)], storage: NSAttributedString)
        -> (head: [(id: String, range: NSRange)], region: NSRange, tail: [(id: String, range: NSRange)])? {
        let delta = edit.added - edit.removed
        let first = order.firstIndex { NSMaxRange($0.range) + 1 >= edit.location } ?? order.count
        let after = order.firstIndex { $0.range.location > edit.location + edit.removed + 1 } ?? order.count
        let head = Array(order[..<first])
        let tail = order[max(first, after)...].map { (id: $0.id, range: NSRange(location: $0.range.location + delta, length: $0.range.length)) }
        let start = head.last.map { NSMaxRange($0.range) } ?? 0
        let end = tail.first?.range.location ?? storage.length
        guard start <= end, end <= storage.length else { return nil }
        // The blocks on either side of the stretch must still be where they were.
        func sits(_ block: (id: String, range: NSRange)) -> Bool {
            block.range.length > 0 && NSMaxRange(block.range) <= storage.length
                && storage.attribute(HBKey.block, at: block.range.location, effectiveRange: nil) as? String == block.id
                && storage.attribute(HBKey.block, at: NSMaxRange(block.range) - 1, effectiveRange: nil) as? String == block.id
        }
        if let last = head.last, !sits(last) { return nil }
        if let first = tail.first, !sits(first) { return nil }
        return (head, NSRange(location: start, length: end - start), tail)
    }

    /// Each block's id and range within `range`, in order. Blocks end at a separator, and a top-level widget
    /// (a table, a diagram) is always a block of its own. Text between separators is one block even if it came
    /// from two: deleting the break between paragraphs joins them, and the block keeps the first one's id and kind.
    private static func forEachBlock(in storage: NSAttributedString, range: NSRange, _ body: (String?, NSRange) -> Void) {
        let limit = min(NSMaxRange(range), storage.length)
        // A widget inside a quote belongs to the quote.
        func isWidget(_ attrs: [NSAttributedString.Key: Any]) -> Bool {
            (attrs[HBKey.kind] as? String) == "widget" && attrs[HBKey.part] == nil
        }
        var index = range.location
        while index < limit {
            var span = NSRange()
            var attrs = storage.attributes(at: index, effectiveRange: &span)
            if (attrs[HBKey.sep] as? Bool) == true {
                index = max(index + 1, min(NSMaxRange(span), limit))
                continue
            }
            let widget = isWidget(attrs)
            var id = attrs[HBKey.block] as? String
            var end = widget ? index + 1 : min(NSMaxRange(span), limit)
            while !widget, end < limit {
                attrs = storage.attributes(at: end, effectiveRange: &span)
                if (attrs[HBKey.sep] as? Bool) == true || isWidget(attrs) { break }
                if id == nil { id = attrs[HBKey.block] as? String }
                end = min(NSMaxRange(span), limit)
            }
            body(id, NSRange(location: index, length: end - index))
            index = end
        }
    }

    /// A changed block, rebuilt from the page's text and styles. A quote keeps each child that didn't change.
    static func rebuildBlock(_ storage: NSAttributedString, range: NSRange, id: UUID, previous: MDBlock?, shown: NSAttributedString?) -> MDBlock? {
        rebuild(storage, range: range, id: id, previous: previous, shown: shown)
    }

    private static func rebuild(_ storage: NSAttributedString, range: NSRange, id: UUID, previous: MDBlock?, shown: NSAttributedString?) -> MDBlock? {
        var isQuote = false
        storage.enumerateAttribute(HBKey.part, in: range) { value, _, stop in
            if value != nil { isQuote = true; stop.pointee = true }
        }
        if isQuote { return quote(storage, range: range, depth: 0, id: id, previous: previous, shown: shown) }
        let kind = storage.attribute(HBKey.kind, at: range.location, effectiveRange: nil) as? String ?? "paragraph"
        return block(storage, range: range, kind: kind, id: id)
    }

    /// A quote `depth` levels in. Each child that shows as it did keeps its original block; the rest are rebuilt,
    /// a quote inside it by the same rule one level down.
    private static func quote(_ storage: NSAttributedString, range: NSRange, depth: Int, id: UUID, previous: MDBlock?, shown: NSAttributedString?) -> MDBlock {
        var children: [MDBlock] = []
        if case .quote(_, let blocks)? = previous { children = blocks }
        var before: [Int: NSAttributedString] = [:]
        if let shown {
            for (part, span) in parts(of: shown, in: NSRange(location: 0, length: shown.length), depth: depth) where before[part] == nil {
                before[part] = shown.attributedSubstring(from: span)
            }
        }
        let text = storage.string as NSString
        var used = Set<Int>()
        var rebuilt: [MDBlock] = []
        for (part, span) in parts(of: storage, in: range, depth: depth) {
            let old = part < children.count && !used.contains(part) ? children[part] : nil
            if old != nil { used.insert(part) }
            if let old, before[part]?.isEqual(to: storage.attributedSubstring(from: span)) == true {
                rebuilt.append(old)
                continue
            }
            // The break before a child belongs to it.
            let body = trimmingBreaks(span, in: text)
            guard body.length > 0 else { continue }
            let kind = storage.attribute(HBKey.kind, at: body.location, effectiveRange: nil) as? String ?? "paragraph"
            if kind == "widget" {
                if let old { rebuilt.append(old) }
                continue
            }
            var nested = false
            storage.enumerateAttribute(HBKey.part, in: body) { value, _, stop in
                if ((value as? [Int])?.count ?? 0) > depth + 1 { nested = true; stop.pointee = true }
            }
            if nested {
                let inner = before[part].map { $0.attributedSubstring(from: trimmingBreaks(NSRange(location: 0, length: $0.length), in: $0.string as NSString)) }
                rebuilt.append(quote(storage, range: body, depth: depth + 1, id: old?.id ?? UUID(), previous: old, shown: inner))
            } else if let child = block(storage, range: body, kind: kind, id: old?.id ?? UUID()) {
                rebuilt.append(child)
            }
        }
        return .quote(id: id, blocks: rebuilt)
    }

    private static func trimmingBreaks(_ range: NSRange, in text: NSString) -> NSRange {
        var body = range
        while body.length > 0, text.character(at: body.location) == 10 {
            body.location += 1
            body.length -= 1
        }
        return body
    }

    /// A quote's children `depth` levels in, in order: each one's index and range. Text without an index
    /// there joins the child before it.
    private static func parts(of storage: NSAttributedString, in range: NSRange, depth: Int) -> [(part: Int, range: NSRange)] {
        var result: [(part: Int, range: NSRange)] = []
        storage.enumerateAttribute(HBKey.part, in: range) { value, span, _ in
            let path = value as? [Int] ?? []
            let part = path.count > depth ? path[depth] : result.last?.part ?? 0
            if let last = result.last, last.part == part {
                result[result.count - 1].range.length = NSMaxRange(span) - last.range.location
            } else {
                result.append((part, span))
            }
        }
        return result
    }

    private static func block(_ storage: NSAttributedString, range: NSRange, kind: String, id: UUID) -> MDBlock? {
        switch kind {
        case "heading":
            let level = storage.attribute(HBKey.level, at: range.location, effectiveRange: nil) as? Int ?? 1
            return .heading(id: id, level: max(1, min(6, level)), inlines: trimmed(inlines(storage, range: range, heading: true)))
        case "code":
            let language = storage.attribute(HBKey.language, at: range.location, effectiveRange: nil) as? String
            return .code(id: id, language: language?.isEmpty == true ? nil : language,
                         text: (storage.string as NSString).substring(with: range).replacingOccurrences(of: PageRenderer.emptyCode, with: ""))
        case "list":
            return listBlock(storage, range: range, id: id)
        case "widget":
            return nil
        default:
            return .paragraph(id: id, inlines: trimmed(inlines(storage, range: range)))
        }
    }

    /// A line break at the very end of a paragraph shows nothing and would save as an extra line.
    private static func trimmed(_ inlines: [MDInline]) -> [MDInline] {
        var result = inlines
        while let last = result.last, last == .hardBreak || last == .softBreak { result.removeLast() }
        return result
    }

    private struct ListLine {
        var depth: Int
        var ordered: Bool
        var number: Int
        var checked: Bool?
        var content: NSRange
    }

    /// Items start at a marker. A line without one continues the item above it.
    private static func listBlock(_ storage: NSAttributedString, range: NSRange, id: UUID) -> MDBlock {
        let text = storage.string as NSString
        var items: [ListLine] = []
        var lineStart = range.location
        while true {
            let newline = text.range(of: "\n", options: [], range: NSRange(location: lineStart, length: NSMaxRange(range) - lineStart))
            let lineEnd = newline.location == NSNotFound ? NSMaxRange(range) : newline.location
            let line = NSRange(location: lineStart, length: lineEnd - lineStart)
            var prefix = NSRange(location: lineStart, length: 0)
            let marker = line.length > 0 ? storage.attribute(HBKey.marker, at: lineStart, longestEffectiveRange: &prefix, in: line) as? Int ?? 0 : 0
            if marker > 0 || items.isEmpty {
                let attrs = line.length > 0 ? storage.attributes(at: lineStart, effectiveRange: nil) : [:]
                let checked = attrs[HBKey.checked] as? Int ?? -1
                let digits = marker > 0 ? text.substring(with: prefix).trimmingCharacters(in: .whitespaces).prefix { $0.isNumber } : ""
                let contentStart = marker > 0 ? NSMaxRange(prefix) : lineStart
                items.append(ListLine(
                    depth: attrs[HBKey.depth] as? Int ?? 0,
                    ordered: attrs[HBKey.ordered] as? Bool ?? false,
                    number: Int(digits.prefix(9)) ?? 1,
                    checked: checked < 0 ? nil : checked == 1,
                    content: NSRange(location: contentStart, length: lineEnd - contentStart)
                ))
            } else {
                items[items.count - 1].content.length = lineEnd - items[items.count - 1].content.location
            }
            if newline.location == NSNotFound { break }
            lineStart = lineEnd + 1
        }
        func take(from start: Int) -> (block: MDBlock, next: Int) {
            let first = items[start]
            var built: [MDListItem] = []
            var index = start
            while index < items.count, items[index].depth >= first.depth {
                let item = items[index]
                index += 1
                var children: [MDBlock] = []
                if index < items.count, items[index].depth > item.depth {
                    let nested = take(from: index)
                    children = [nested.block]
                    index = nested.next
                }
                built.append(MDListItem(checked: item.checked, inlines: inlines(storage, range: item.content), children: children))
            }
            let list = MDBlock.list(id: start == 0 ? id : UUID(), ordered: first.ordered, start: first.ordered ? first.number : 1, items: built)
            return (list, index)
        }
        return take(from: 0).block
    }

    /// Inline Markdown from styled text. Runs that differ only in something Markdown can't say (a pasted
    /// font, say) are joined back into one span, so a bold phrase stays one `**…**`.
    static func inlines(_ storage: NSAttributedString, range: NSRange, heading: Bool = false) -> [MDInline] {
        guard range.length > 0 else { return [] }
        var output: [MDInline] = []
        var lastImage: InlineImage?
        var lastFootnote: FootnoteMark?
        /// The link by reference the last run was in: its next run belongs to it, and the next link by reference,
        /// even one with the same label, is another.
        var lastReference: ReferenceMark?
        /// Where each link by reference went in the output, with its mark.
        var references: [(index: Int, mark: ReferenceMark)] = []
        storage.enumerateAttributes(in: range) { attrs, subrange, _ in
            if (attrs[HBKey.marker] as? Int ?? 0) > 0 { return }
            if let latex = attrs[HBKey.math] as? String {
                output.append(.math(latex))
                return
            }
            // A footnote's label, once however many runs it shows in; what's typed inside it isn't the label.
            if let note = attrs[HBKey.footnote] as? FootnoteMark {
                if note !== lastFootnote { output.append(.footnote(label: note.label, definition: note.definition)) }
                lastFootnote = note
                return
            }
            lastFootnote = nil
            // The break after a `<br>` and the picture after an `<img>` are the page's; the file has the tag.
            if attrs[.attachment] != nil || attrs[HBKey.shownForTag] != nil || attrs[HBKey.emptyBlock] != nil { return }
            let raw = (storage.string as NSString).substring(with: subrange)
            let traits = Self.traits(attrs)
            // What an HTML tag around the text gave it isn't Markdown's to write: the tag is in the text itself.
            let fromTag = attrs[HBKey.fromTag] as? Int ?? 0
            // Headings are set semibold throughout, so there only the **bold** mark counts.
            let bold = (heading ? (attrs[HBKey.strong] as? Bool) == true : traits.contains(.boldFontMask)) && fromTag & TagEffect.bold == 0
            let italic = traits.contains(.italicFontMask) && fromTag & TagEffect.italic == 0
            let strike = ((attrs[.strikethroughStyle] as? Int) ?? 0) != 0 && fromTag & TagEffect.strike == 0
            let code = (attrs[HBKey.code] as? Bool) == true
            let link = fromTag & TagEffect.link != 0 ? nil : (attrs[.link] as? String) ?? (attrs[.link] as? URL)?.absoluteString
            let reference = attrs[HBKey.reference] as? ReferenceMark
            let image = attrs[HBKey.image] as? InlineImage
            // An HTML tag's characters are written back exactly as they stand, whatever has been typed into them.
            let tag = attrs[HBKey.tag] != nil
            // The same image in neighbouring runs (its alt text half bold, say) is one image.
            if let image, image === lastImage, case .image(let alt, let url)? = output.last {
                output[output.count - 1] = .image(alt: alt + raw, url: url)
                return
            }
            lastImage = image
            for (index, piece) in raw.components(separatedBy: "\n").enumerated() {
                if index > 0 { append(.hardBreak, to: &output) }
                if piece.isEmpty { continue }
                // A definition's line is saved as it stands, whatever has been typed into it.
                if attrs[HBKey.definition] != nil {
                    append(.definition(piece), to: &output)
                    continue
                }
                // Markdown the page shows as written is saved as it stands; what's around it is still Markdown's.
                var inline: MDInline = tag ? .html(piece) : code ? .code(piece) : attrs[HBKey.verbatim] != nil ? .verbatim(piece) : .text(piece)
                if let image, !tag { inline = .image(alt: piece == image.placeholder ? "" : piece, url: image.url) }
                if strike { inline = .strike([inline]) }
                if bold && italic { inline = .strong([.emphasis([inline])]) }
                else if bold { inline = .strong([inline]) }
                else if italic { inline = .emphasis([inline]) }
                if let link, let reference, reference.url == link {
                    if reference === lastReference, case .reference(var words, let label, let url, _)? = output.last {
                        append(inline, to: &words)
                        output[output.count - 1] = .reference(text: words, label: label, url: url)
                        continue
                    }
                    inline = .reference(text: [inline], label: reference.label, url: link)
                    references.append((output.count, reference))
                } else if let link {
                    inline = .link(text: [inline], url: link)
                }
                append(inline, to: &output)
            }
            lastReference = reference
        }
        // A reference whose words are as they were is saved as the file has it. `[docs]` finds its link by its words,
        // so once they're `docXs` it's written `[docXs][docs]`.
        for (index, mark) in references {
            guard case .reference(let words, let label, let url, _) = output[index] else { continue }
            if let wiki = mark.wiki {
                output[index] = wiki.showing(words)
                continue
            }
            let saved = MarkdownSerializer.serializeInlines(words)
            if saved == mark.words {
                output[index] = .reference(text: words, label: label, url: url, written: mark.written)
            } else if label?.isEmpty ?? true, MarkdownParser.referenceKey(saved) != mark.key {
                output[index] = .reference(text: words, label: mark.writtenWords, url: url)
            }
        }
        return output
    }

    private static func append(_ inline: MDInline, to output: inout [MDInline]) {
        func joined(_ a: [MDInline], _ b: [MDInline]) -> [MDInline] {
            var result = a
            for item in b { append(item, to: &result) }
            return result
        }
        let merged: MDInline?
        switch (output.last, inline) {
        case (.text(let a)?, .text(let b)): merged = .text(a + b)
        case (.code(let a)?, .code(let b)): merged = .code(a + b)
        case (.strong(let a)?, .strong(let b)): merged = .strong(joined(a, b))
        case (.emphasis(let a)?, .emphasis(let b)): merged = .emphasis(joined(a, b))
        case (.strike(let a)?, .strike(let b)): merged = .strike(joined(a, b))
        case (.link(let a, let url)?, .link(let b, let other)) where url == other: merged = .link(text: joined(a, b), url: url)
        case (.definition(let a)?, .definition(let b)): merged = .definition(a + b)
        case (.verbatim(let a)?, .verbatim(let b)): merged = .verbatim(a + b)
        default: merged = nil
        }
        if let merged {
            output[output.count - 1] = merged
        } else {
            output.append(inline)
        }
    }
}
