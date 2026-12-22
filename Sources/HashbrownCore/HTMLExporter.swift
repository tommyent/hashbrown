#if canImport(AppKit)
import AppKit

/// A stand-alone page. Only generated markup is emitted, including for raw HTML in the note.
public enum HTMLExporter {
    public static func page(markdown: String, title: String, beside file: URL?) throws -> String {
        let document = MDDocument.parse(MarkdownComments.strippingComments(from: markdown))
        let writer = HTMLWriter(document, folder: file?.deletingLastPathComponent())
        let body = writer.blocks(document.visibleBlocks)
        guard writer.remaining >= 0 else { throw CocoaError(.fileWriteOutOfSpace, userInfo: [
            NSLocalizedDescriptionKey: "The pictures in this page exceed 64 MB of embedded HTML. Try a smaller page."
        ]) }
        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
        <meta name="referrer" content="no-referrer">
        <title>\(HTMLFilePreview.escape(title))</title>
        <style>
        :root { color-scheme: light dark; --paper: #fffcf7; --ink: #302a24; --accent: #994300; --soft: #f6eee3; --rule: #d9cdbd; }
        @media screen and (prefers-color-scheme: dark) {
          :root { --paper: #1b1816; --ink: #eee7db; --accent: #f5bc77; --soft: #2a2521; --rule: #584e44; }
          .math { filter: invert(1); }
        }
        body { margin: auto; padding: 4vh clamp(1rem, 5vw, 4rem) 8vh; max-width: 44rem; background: var(--paper); color: var(--ink); font: 1.1rem/1.65 system-ui, sans-serif; overflow-wrap: anywhere; }
        h1,h2,h3,h4,h5,h6 { line-height: 1.2; margin: 1.6em 0 .5em; text-wrap: balance; scroll-margin: 1em; }
        h1 { font-size: clamp(2rem, 5vw, 3rem); letter-spacing: -.035em; margin-top: .5em; }
        a { color: var(--accent); text-underline-offset: .18em; }
        :target { background: var(--soft); }
        blockquote,aside { margin: 1.4em 0; padding: .8em 1em; border-inline-start: .2em solid var(--accent); background: var(--soft); }
        blockquote > :first-child,td p,th p { margin-top: 0; }
        blockquote > :last-child,aside > :last-child,td p,th p { margin-bottom: 0; }
        hr { border: 0; border-top: 1px solid var(--rule); margin: 2em 0; }
        table { border-collapse: collapse; width: 100%; }
        .scroll,pre { overflow-x: auto; }
        th,td { border: 1px solid var(--rule); padding: .45em .75em; }
        th,code,kbd,pre { background: var(--soft); }
        pre { padding: 1em; border-radius: .45em; }
        kbd { border: 1px solid var(--rule); border-radius: .25em; padding: .1em .3em; }
        code,kbd { font-size: .92em; }
        img { max-width: 100%; height: auto; vertical-align: middle; }
        .task { list-style: none; }
        .task > span { display: inline-block; margin-inline-start: -1.4em; width: 1.4em; }
        .diagram { display: block; background: white; border-radius: .5em; }
        .left { text-align: left; } .center { text-align: center; } .right { text-align: right; }
        summary { cursor: pointer; font-weight: 600; }
        </style>
        </head>
        <body>
        <main>
        \(body)
        </main>
        </body>
        </html>
        """
    }

    /// Blocks for another app to paste: what they are and nothing of how the page looks, so they take the looks of
    /// the mail or document they land in.
    public static func fragment(_ blocks: [MDBlock], beside file: URL?) -> String {
        pasted(beside: file) { $0.blocks(blocks) }
    }

    /// The same for words from inside a sentence, which go into the one they're pasted in.
    public static func fragment(words: [MDInline], beside file: URL?) -> String {
        pasted(beside: file) { $0.inline(words) }
    }

    private static func pasted(beside file: URL?, _ body: (HTMLWriter) -> String) -> String {
        // Without the charset, Apple's reader takes the text for Latin-1.
        "<meta charset=\"utf-8\">" + body(HTMLWriter(MDDocument(blocks: []), folder: file?.deletingLastPathComponent(), pasting: true))
    }
}

private final class HTMLWriter {
    let folder: URL?
    let escape = HTMLFilePreview.escape
    /// For the clipboard: no styles or anchors to lean on, and only links that work away from the page.
    let pasting: Bool
    var remaining: Int
    var anchors: IndexingIterator<[String]>
    let headingIDs: Set<String>

    init(_ document: MDDocument, folder: URL?, pasting: Bool = false) {
        self.folder = folder
        self.pasting = pasting
        // Every copy pays for its pictures, wanted or not.
        remaining = (pasting ? 8 : 64) * 1024 * 1024
        let ids = HeadingOutline.targets(in: document, includingNested: true).map(\.heading.anchor)
        anchors = ids.makeIterator()
        headingIDs = Set(ids)
    }

    func blocks(_ blocks: [MDBlock], insideList: Bool = false) -> String {
        blocks.map { block -> String in
            switch block {
            case .heading(_, let level, let words):
                let id = insideList ? nil : anchors.next()
                let attribute = id.map { " id=\"\(escape($0))\"" } ?? ""
                return "<h\(level)\(attribute)>\(inline(words))</h\(level)>"
            case .paragraph(_, let words):
                let text = inline(words)
                return text.isEmpty ? "" : "<p>\(text)</p>"
            case .list(_, let ordered, let start, let items):
                let tag = ordered ? "ol" : "ul"
                let number = ordered && start != 1 ? " start=\"\(start)\"" : ""
                let body = items.map { item in
                    let start = item.checked.map { "<li class=\"task\"><span>\($0 ? "☑" : "☐")</span>\(pasting ? " " : "")" } ?? "<li>"
                    return "\(start)\(inline(item.inlines))\(self.blocks(item.children, insideList: true))</li>"
                }.joined(separator: "\n")
                return "<\(tag)\(number)>\n\(body)\n</\(tag)>"
            case .quote(_, let children):
                return "<blockquote>\(self.blocks(children, insideList: insideList))</blockquote>"
            case .callout(_, let kind, let title, let children):
                let label = title.isEmpty ? kind.title : title
                return "<aside><strong>\(escape(label))</strong>\(self.blocks(children, insideList: insideList))</aside>"
            case .code(_, let language, let code):
                if language?.lowercased() == "mermaid", let drawing = diagram(code) { return drawing }
                return "<pre><code>\(escape(code))</code></pre>"
            case .table(_, let alignment, let header, let rows):
                func row(_ cells: [MDCell], _ tag: String) -> String {
                    let columns = cells.enumerated().map { index, cell in
                        let align = alignment.indices.contains(index) ? alignment[index] : .left
                        return "<\(tag)\(side(align))>\(inline(cell.inlines))</\(tag)>"
                    }
                    return "<tr>" + columns.joined() + "</tr>"
                }
                return table("<thead>" + row(header, "th") + "</thead><tbody>" + rows.map { row($0, "td") }.joined() + "</tbody>")
            case .image(_, let alt, let url): return "<p>\(picture(url, alt: alt))</p>"
            case .math(_, let latex): return "<p\(side(.center))>\(math(latex, display: true))</p>"
            case .rule: return "<hr>"
            case .html(_, let source): return flow(HTMLContent.flow(source))
            }
        }.joined(separator: "\n")
    }

    func table(_ rows: String) -> String {
        pasting ? "<table border=\"1\" cellspacing=\"0\" cellpadding=\"6\">\(rows)</table>"
            : "<div class=\"scroll\"><table>\(rows)</table></div>"
    }

    func side(_ align: Align) -> String {
        " \(pasting ? "align" : "class")=\"\(align.rawValue)\""
    }

    // A remote badge inside a link must keep the destination of the link.
    func link(_ url: String?, _ content: (Bool) -> String) -> String {
        guard let url, let href = address(url) else { return content(false) }
        return "<a href=\"\(href)\">\(content(true))</a>"
    }

    func address(_ source: String) -> String? {
        let url = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, !url.hasPrefix("/"), !url.hasPrefix("~"), !url.contains("\\"),
              url.rangeOfCharacter(from: .controlCharacters) == nil,
              HTMLSafe.allows(url, schemes: HTMLSafe.linkSchemes) else { return nil }
        // `notes.md` or `#setup` pasted into a web page would lead somewhere on that site.
        if pasting, URLComponents(string: url)?.scheme == nil { return nil }
        if url.hasPrefix("#") {
            let fragment = String(url.dropFirst())
            let id = LinkCheck.slug(fragment.removingPercentEncoding ?? fragment)
            if headingIDs.contains(id) { return "#" + escape(id) }
        }
        return escape(url)
    }

    func inline(_ words: [MDInline], insideLink: Bool = false) -> String {
        var anchor = false
        let result = words.map { word -> String in
            let linked = insideLink || anchor
            switch word {
            case .text(let text), .verbatim(let text): return escape(text)
            case .softBreak: return "\n"
            case .hardBreak: return "<br>\n"
            case .code(let code): return "<code>\(escape(code))</code>"
            case .emphasis(let nested): return "<em>\(inline(nested, insideLink: linked))</em>"
            case .strong(let nested): return "<strong>\(inline(nested, insideLink: linked))</strong>"
            case .strike(let nested): return "<del>\(inline(nested, insideLink: linked))</del>"
            case .link(let nested, let address), .reference(let nested, _, let address, _):
                if linked { return inline(nested, insideLink: true) }
                return link(address) { inline(nested, insideLink: $0) }
            case .wiki(let wiki):
                guard !linked, wiki.page.isEmpty, let heading = wiki.heading else { return escape(wiki.words) }
                return link("#" + heading) { _ in escape(wiki.words) }
            case .image(let alt, let source): return picture(source, alt: alt, linked: linked)
            case .math(let latex): return math(latex, display: false)
            case .definition: return ""
            case .footnote(let label, let definition):
                let id = "fn:" + escape(label)
                if (linked || pasting) && !definition { return "<sup>\(escape(label))</sup>" }
                return definition ? "<strong id=\"\(id)\">\(escape(label)).</strong>"
                    : "<sup><a href=\"#\(id)\">\(escape(label))</a></sup>"
            case .html(let source):
                guard let tag = InlineTag(source), HTMLSafe.inText.contains(tag.name) else { return "" }
                if tag.name == "a" {
                    if tag.closing {
                        defer { anchor = false }
                        return anchor ? "</a>" : ""
                    }
                    guard !linked, let value = tag.attributes["href"], let href = address(value) else { return "" }
                    anchor = true
                    return "<a href=\"\(href)\">"
                }
                if tag.closing { return "</\(tag.name)>" }
                if tag.name == "img" {
                    return picture(tag.attributes["src"] ?? "", alt: tag.attributes["alt"] ?? "", linked: linked)
                }
                return "<\(tag.name)>"
            }
        }.joined()
        return anchor ? result + "</a>" : result
    }

    // The same filtered drawing instructions as the page, including Markdown inside details.
    func flow(_ items: [HTMLFlow]) -> String {
        func runs(_ words: [HTMLRun]) -> String {
            words.map { run in
                if run.isBreak { return "<br>" }
                var body = escape(run.text)
                if run.bold { body = "<strong>\(body)</strong>" }
                if run.italic { body = "<em>\(body)</em>" }
                if run.strike { body = "<del>\(body)</del>" }
                if run.code { body = "<code>\(body)</code>" }
                if run.key { body = "<kbd>\(body)</kbd>" }
                if run.script != 0 {
                    let tag = run.script > 0 ? "sup" : "sub"
                    body = "<\(tag)>\(body)</\(tag)>"
                }
                return link(run.link) { _ in body }
            }.joined()
        }
        func align(_ value: Align?) -> String { value.map(side) ?? "" }
        return items.map { item -> String in
            switch item {
            case .text(let words, let side, let level):
                let tag = level == 0 ? "p" : "h\(level)"
                return "<\(tag)\(align(side))>\(runs(words))</\(tag)>"
            case .pictures(let pictures, let side):
                let body = pictures.map { image in
                    link(image.link) { picture(image.source, alt: image.alt, linked: $0) }
                }.joined(separator: " ")
                return "<p\(align(side))>\(body)</p>"
            case .table(let rows, _):
                return table(rows.map { row in
                    let cells = row.map { cell in
                        let tag = cell.header ? "th" : "td"
                        return "<\(tag)\(align(cell.align)) colspan=\"\(cell.span)\">\(flow(cell.flow))</\(tag)>"
                    }
                    return "<tr>\(cells.joined())</tr>"
                }.joined())
            case .details(let summary, let body, let open):
                return "<details\(open ? " open" : "")><summary>\(runs(summary))</summary>\(flow(body))</details>"
            case .list(let entries, let ordered):
                let tag = ordered ? "ol" : "ul"
                return "<\(tag)>" + entries.map { "<li>\(flow($0))</li>" }.joined() + "</\(tag)>"
            case .quote(let children): return "<blockquote>\(flow(children))</blockquote>"
            case .code(let text): return "<pre><code>\(escape(text))</code></pre>"
            case .rule: return "<hr>"
            }
        }.joined()
    }

    func picture(_ source: String, alt: String, linked: Bool = false) -> String {
        let label = escape(alt.isEmpty ? "Image" : alt)
        if let scheme = URLComponents(string: source)?.scheme?.lowercased(), HTMLSafe.pictureSchemes.contains(scheme) {
            return linked ? label : link(source) { _ in label }
        }
        guard remaining > 0, let data = HTMLFilePreview.asset(source, folder: folder),
              data.prefix(11).lowercased() == "data:image/" else {
            return label
        }
        remaining -= data.utf8.count
        return remaining < 0 ? label : "<img src=\"\(escape(data))\" alt=\"\(escape(alt))\">"
    }

    func png(_ rep: NSBitmapImageRep, name: String, label: String, width: CGFloat) -> String? {
        guard let data = rep.representation(using: .png, properties: [:]) else { return nil }
        let encoded = data.base64EncodedString()
        remaining -= encoded.utf8.count
        guard remaining >= 0 else { return nil }
        return "<img class=\"\(name)\" alt=\"\(escape(label))\" width=\"\(Int(ceil(width)))\" src=\"data:image/png;base64,\(encoded)\">"
    }

    func math(_ latex: String, display: Bool) -> String {
        let fallback = "<code>\(escape(latex))</code>"
        guard remaining > 0 else { return fallback }
        let image = MathRenderer.image(latex: latex, fontSize: 17, color: .black, display: display)
        guard let data = image.tiffRepresentation, let rep = NSBitmapImageRep(data: data) else { return fallback }
        return png(rep, name: "math", label: latex, width: image.size.width) ?? fallback
    }

    func diagram(_ code: String) -> String? {
        guard remaining > 0 else { return nil }
        let diagram = MermaidDiagram.parse(code)
        guard diagram.kind.drawable else { return nil }
        let width: CGFloat = 760
        let height = ceil(MermaidArtist.height(diagram, width: width, scale: 1))
        guard height > 24, height <= 4096,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width) * 2, pixelsHigh: Int(height) * 2,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let bounds = NSRect(x: 0, y: 0, width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: 2, y: 2)
        HBTheme.light.diagramFill.setFill()
        bounds.fill()
        MermaidArtist.draw(diagram, in: bounds.insetBy(dx: 12, dy: 12), theme: .light, scale: 1)
        NSGraphicsContext.restoreGraphicsState()
        return png(rep, name: "diagram", label: MermaidArtist.describe(diagram), width: width)
    }
}
#endif
