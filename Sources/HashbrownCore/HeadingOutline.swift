import Foundation

/// A heading as `hashbrown outline` lists it.
public struct OutlineHeading: Equatable, Sendable {
    public let level: Int
    public let title: String
    /// GitHub's anchor for it, numbered when the title repeats.
    public let anchor: String
    /// The line of the file it starts on, counting from 1.
    public let line: Int
}

public enum HeadingOutline {
    /// A file's headings, top level only (not those in quotes or lists), in order. Each line is where the parser
    /// read the heading, so a title with code or styles, or one quoted earlier in the text, has its own line.
    public static func entries(_ text: String) -> [OutlineHeading] {
        var seen: [String: Int] = [:]
        let document = MDDocument.parse(text)
        return document.blocks.compactMap { block in
            guard case .heading(let id, let level, let inlines) = block else { return nil }
            let title = inlines.plain
            // As GitHub numbers a repeated heading's anchor.
            let base = LinkCheck.slug(title)
            let count = seen[base, default: 0]
            seen[base] = count + 1
            return OutlineHeading(level: level, title: title, anchor: count == 0 ? base : "\(base)-\(count)", line: document.sources[id]?.line ?? 0)
        }
    }
}
