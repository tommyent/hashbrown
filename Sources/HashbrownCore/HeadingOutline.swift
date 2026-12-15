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
        targets(in: MDDocument.parse(text)).map(\.heading)
    }

    /// Count every address the link checker accepts, even when the outline leaves a quote out.
    /// A nested heading scrolls to the quote or callout that owns it on the page.
    static func targets(in document: MDDocument, includingNested: Bool = false) -> [(block: UUID, heading: OutlineHeading)] {
        var used: [String: Int] = [:]
        var result: [(UUID, OutlineHeading)] = []
        func visit(_ blocks: [MDBlock], parent: UUID? = nil) {
            for block in blocks {
                switch block {
                case .heading(let id, let level, let inlines):
                    let title = inlines.plain
                    let base = LinkCheck.slug(title)
                    var anchor = base
                    while used[anchor] != nil {
                        used[base, default: 0] += 1
                        anchor = "\(base)-\(used[base, default: 0])"
                    }
                    used[anchor] = 0
                    if parent == nil || includingNested {
                        result.append((parent ?? id, OutlineHeading(level: level, title: title, anchor: anchor,
                                                                   line: document.sources[id]?.line ?? 0)))
                    }
                case .quote(let id, let inner), .callout(let id, _, _, let inner):
                    visit(inner, parent: parent ?? id)
                default: break
                }
            }
        }
        visit(document.blocks)
        return result
    }

    static func contents(in document: MDDocument) -> MDBlock? {
        var sections = targets(in: document).filter { !$0.heading.anchor.isEmpty }
        // A lone leading H1 above the sections is the title of the document.
        if sections.count > 1, sections[0].block == document.blocks.first?.id,
           sections[0].heading.level == 1, sections.dropFirst().allSatisfy({ $0.heading.level > 1 }) {
            sections.removeFirst()
        }
        guard !sections.isEmpty else { return nil }
        var levels: [Int] = []
        let lines = sections.map { section -> ListLine in
            let heading = section.heading
            while let last = levels.last, last >= heading.level { levels.removeLast() }
            levels.append(heading.level)
            let label = heading.title.components(separatedBy: .newlines).joined(separator: " ")
            return ListLine(depth: levels.count - 1, ordered: false, checked: nil,
                            inlines: [.link(text: [.text(label)], url: "#" + heading.anchor)])
        }
        return ListOutline.list(id: UUID(), start: 1, lines: lines)
    }
}
