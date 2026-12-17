import Foundation

/// `hashbrown://open?path=…`, with `&heading=…` or `&line=…`: how scripts and coding agents show a file in
/// Hashbrown at a place in it. `hashbrown open` writes it and the app reads it.
public enum OpenLink {
    /// With a sender, the link is an agent's (`from`, `agent`, `model`): the app puts the file in its From agents window.
    public static func url(path: String, heading: String? = nil, line: Int? = nil, sender: AgentSender? = nil) -> URL? {
        var link = URLComponents()
        link.scheme = "hashbrown"
        link.host = "open"
        link.queryItems = [URLQueryItem(name: "path", value: path)]
            + (heading.map { [URLQueryItem(name: "heading", value: $0)] } ?? [])
            + (line.map { [URLQueryItem(name: "line", value: String($0))] } ?? [])
            + (sender.map { [URLQueryItem(name: "from", value: $0.name), URLQueryItem(name: "agent", value: $0.family.rawValue)] } ?? [])
            + (sender?.model.map { [URLQueryItem(name: "model", value: $0)] } ?? [])
        return link.url
    }

    /// Who sent a `hashbrown://open` link: nil without `agent`, which is how Finder's and a script's own links stay
    /// as they were. A family Hashbrown doesn't know is `other`.
    public static func sender(_ text: String) -> AgentSender? {
        guard parse(text) != nil, let link = URLComponents(string: text) else { return nil }
        func value(_ name: String) -> String? { link.queryItems?.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        guard let agent = value("agent") else { return nil }
        let family = AgentFamily(rawValue: agent.lowercased()) ?? .other
        return AgentSender(name: value("from") ?? family.rawValue, family: family, model: value("model"))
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
