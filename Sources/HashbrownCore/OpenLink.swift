import Foundation

/// `hashbrown://open?path=…`, with `&heading=…` or `&line=…`: how scripts and coding agents show a file in
/// Hashbrown at a place in it. `hashbrown open` writes it and the app reads it.
public enum OpenLink {
    public static func url(path: String, heading: String? = nil, line: Int? = nil) -> URL? {
        var link = URLComponents()
        link.scheme = "hashbrown"
        link.host = "open"
        link.queryItems = [URLQueryItem(name: "path", value: path)]
            + (heading.map { [URLQueryItem(name: "heading", value: $0)] } ?? [])
            + (line.map { [URLQueryItem(name: "line", value: String($0))] } ?? [])
        return link.url
    }

    /// The path (`~` expanded), and the heading or the line it names, of a `hashbrown://open` link. Nil for any
    /// other link, or one without a path.
    public static func parse(_ text: String) -> (path: String, heading: String?, line: Int?)? {
        guard let link = URLComponents(string: text), link.scheme?.lowercased() == "hashbrown", link.host?.lowercased() == "open" else { return nil }
        func value(_ name: String) -> String? { link.queryItems?.first { $0.name == name }?.value }
        guard let path = value("path"), !path.isEmpty else { return nil }
        let heading = value("heading").flatMap { $0.isEmpty ? nil : $0 }
        let line = value("line").flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
        return ((path as NSString).expandingTildeInPath, heading, line)
    }
}
