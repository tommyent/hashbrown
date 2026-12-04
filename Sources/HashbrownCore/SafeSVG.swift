import Foundation

/// Keep only inert SVG geometry before handing a same-folder image to WebKit.
enum SafeSVG {
    static func make(_ data: Data) -> Data? {
        guard data.count <= 1024 * 1024,
              let text = String(data: data, encoding: .utf8),
              text.range(of: "<!DOCTYPE", options: .caseInsensitive) == nil else { return nil }
        let sanitizer = Sanitizer()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = sanitizer
        guard parser.parse(), sanitizer.sawRoot, sanitizer.open.isEmpty else { return nil }
        return Data(sanitizer.output.utf8)
    }

    private final class Sanitizer: NSObject, XMLParserDelegate {
        private static let elements: Set<String> = [
            "svg", "g", "path", "rect", "circle", "ellipse", "line", "polyline", "polygon", "title", "desc", "text", "tspan"
        ]
        /// Elements whose words are drawn or read: a chart's labels are `text`.
        private static let worded: Set<String> = ["title", "desc", "text", "tspan"]
        private static let attributes: Set<String> = [
            "viewBox", "preserveAspectRatio", "width", "height", "fill", "fill-rule", "stroke",
            "stroke-width", "stroke-linecap", "stroke-linejoin", "stroke-dasharray", "clip-rule",
            "opacity", "fill-opacity", "stroke-opacity", "transform", "d", "points", "x", "y",
            "x1", "x2", "y1", "y2", "cx", "cy", "r", "rx", "ry",
            "dx", "dy", "text-anchor", "dominant-baseline", "font-size", "font-weight", "font-family", "class"
        ]

        var output = ""
        var open: [String] = []
        var sawRoot = false
        private var omittedDepth = 0

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes values: [String: String]) {
            if omittedDepth > 0 { omittedDepth += 1; return }
            guard Self.elements.contains(name), sawRoot || name == "svg" else { omittedDepth = 1; return }
            if !sawRoot { sawRoot = true }
            output += name == "svg" ? "<svg xmlns=\"http://www.w3.org/2000/svg\"" : "<\(name)"
            for key in values.keys.sorted() where Self.attributes.contains(key) {
                guard let value = values[key] else { continue }
                let lower = value.lowercased()
                guard !value.contains("\\"), !lower.contains("url("), !lower.contains("http:"),
                      !lower.contains("https:"), !lower.contains("javascript:") else { continue }
                output += " \(key)=\"\(Self.escape(value))\""
            }
            output += ">"
            open.append(name)
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if omittedDepth > 0 { omittedDepth -= 1; return }
            guard open.last == name else { return }
            open.removeLast()
            output += "</\(name)>"
        }

        func parser(_ parser: XMLParser, foundCharacters text: String) {
            // Not the words of an element left out inside one (a script in a text).
            if omittedDepth == 0, let last = open.last, Self.worded.contains(last) { output += Self.escape(text) }
        }

        private static func escape(_ value: String) -> String {
            value.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
    }
}
