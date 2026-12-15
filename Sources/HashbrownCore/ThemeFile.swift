#if canImport(AppKit)
import AppKit

/// Both looks share a name. Only the colors from the JSON file are used to draw a page.
public struct ThemeFile {
    let id: String
    public let name: String
    let light: HBTheme?
    let dark: HBTheme?
    let data: Data
    static let byteLimit = 16_384

    struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    public init(url: URL) throws {
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw Problem("Choose a JSON file.")
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try self.init(data: handle.read(upToCount: Self.byteLimit + 1) ?? Data())
    }

    init(data: Data) throws {
        guard data.count <= Self.byteLimit else { throw Problem("Choose a theme file no larger than 16 KB.") }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let key = object["id"] as? String, let name = object["name"] as? String,
              object.keys.allSatisfy({ ["id", "name", "light", "dark"].contains($0) }) else {
            throw Problem("Use a JSON object with id, name and a light or dark palette.")
        }
        guard (1...64).contains(key.utf8.count), key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            throw Problem("Use up to 64 letters, numbers, hyphens or underscores for the theme ID.")
        }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...48).contains(title.count), title.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw Problem("Use a theme name between 1 and 48 characters on one line.")
        }
        let id = "custom." + key.lowercased()
        self.id = id
        self.name = title
        self.data = data

        func look(_ dark: Bool) throws -> HBTheme? {
            let kind = dark ? "dark" : "light"
            guard let palette = object[kind] else { return nil }
            guard let strings = palette as? [String: String] else {
                throw Problem("Use a list of named hex colors inside the \(kind) palette.")
            }
            let keys = ["paper", "ink", "accent", "muted", "code", "line", "link", "find", "keyword", "string",
                        "number", "node", "comment", "type", "header", "accentInk", "second", "focus",
                        "note", "tip", "important", "warning", "caution"]
            var colors: [String: UInt32] = [:]
            for (key, value) in strings {
                guard keys.contains(key) else { throw Problem("Unknown color “\(key.prefix(48))” in the \(kind) palette.") }
                let hex = value.hasPrefix("#") ? value.dropFirst() : value[...]
                guard hex.utf8.count == 6, hex.allSatisfy(\.isHexDigit), let color = UInt32(hex, radix: 16) else {
                    throw Problem("Use six hex digits for \(kind).\(key), such as #507080.")
                }
                colors[key] = color
            }
            guard let paper = colors["paper"], let ink = colors["ink"], let accent = colors["accent"] else {
                throw Problem("Include paper, ink and accent in the \(kind) palette.")
            }
            let code = colors["code"] ?? paper
            let node = colors["node"] ?? code
            let header = colors["header"] ?? code
            for background in [paper, code, node, header] {
                guard HBTheme.contrast(HBTheme.hex(background), dark ? .white : .black) >= 4.5 else {
                    throw Problem("Use \(dark ? "darker" : "lighter") backgrounds for the \(kind) palette so text stays readable.")
                }
            }
            let second = colors["second"] ?? accent
            let find = colors["find"] ?? (dark ? 0xF3B743 : 0xFBE18B)
            let result = HBTheme.make(id, title, dark: dark, paper: paper, ink: ink,
                                      muted: colors["muted"] ?? ink, accent: accent, code: code,
                                      line: colors["line"] ?? accent, link: colors["link"] ?? accent, find: find,
                                      keyword: colors["keyword"] ?? accent, string: colors["string"] ?? second,
                                      number: colors["number"] ?? second, node: node,
                                      callouts: ["note", "tip", "important", "warning", "caution"].map { colors[$0] ?? accent },
                                      comment: colors["comment"] ?? colors["muted"] ?? ink, type: colors["type"] ?? accent,
                                      header: header, accentInk: colors["accentInk"] ?? paper,
                                      second: second, focus: colors["focus"] ?? find)
            guard HBTheme.contrast(result.ink, result.tableHeader) >= 4.5 else {
                throw Problem("Choose a table header closer to the \(kind) page background.")
            }
            return result
        }
        light = try look(false)
        dark = try look(true)
        guard light != nil || dark != nil else { throw Problem("Include a light or dark palette, or both.") }
    }

    func look(dark wanted: Bool) -> HBTheme {
        (wanted ? dark : light) ?? light ?? dark ?? .paper
    }
}
#endif
