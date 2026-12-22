#if APP_CHECKS
import AppKit

extension AppChecks {
    /// ⌘C hands other apps the selection's structure and none of the page's looks: the audit copied from a dark theme
    /// came into Gmail as white words on white, with "•" typed in for lists (the owner, 2026-12-21).
    static func checkCopyForOtherApps() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let page = Page("""
        # Audit

        Read of `main`, **not** run. See [the site](https://example.com) and [notes](notes.md).

        1. First
        2. Second
           - inner

        | A | B |
        |---|--:|
        | one | two |

        ```swift
        let a = 1 < 2
        ```

        - [x] done

        """)
        func copy(_ from: String, through to: String) -> (html: String, text: String) {
            let text = page.view.string as NSString
            let start = text.range(of: from).location, end = NSMaxRange(text.range(of: to))
            page.view.setSelectedRange(NSRange(location: start, length: end - start))
            board.clearContents()
            _ = page.view.writeSelection(to: board, types: page.view.writablePasteboardTypes)
            return (board.string(forType: .html) ?? "", board.string(forType: .string) ?? "")
        }
        let all = copy("Audit", through: "done")
        for piece in ["<h1>Audit</h1>", "<code>main</code>", "<strong>not</strong>", "<a href=\"https://example.com\">the site</a>",
                      "<ol>", "<li>First</li>", "<li>inner</li>", "<table", "two</td>", "<pre><code>let a = 1 &lt; 2</code></pre>", "☑</span> done"] {
            expect(all.html.contains(piece), "Copy gives other apps \(piece)", all.html)
        }
        expect(all.html.contains("and notes."), "a link to a file on this Mac is copied as its words", all.html)
        expect(!all.html.contains("•") && !all.html.contains("1.  "), "a list's markers aren't typed into the copied words", all.html)
        for look in ["color", "font", "background", "<style"] {
            expect(!all.html.lowercased().contains(look), "Copy leaves the page's \(look) out", all.html)
        }
        expect(board.data(forType: .rtf) == nil && board.data(forType: .rtfd) == nil, "and there's no rich text with the theme's colours in it")
        expect(copy("not", through: "run").html.hasSuffix("<strong>not</strong> run"), "words inside a paragraph are copied as words, not a paragraph",
               copy("not", through: "run").html)
        expect(copy("irs", through: "irs").html.hasSuffix(">irs"), "and words inside a list item, not a list", copy("irs", through: "irs").html)
        let headingWords = copy("udi", through: "udi").html
        expect(headingWords.hasSuffix(">udi"), "part of a heading leaves the heading's font weight behind", headingWords)
        expect(page.saved.isEmpty, "copying never changes the document")

        expect(all.text.contains("| one | two |") && all.text.contains("☑  done") && !all.text.contains("\u{FFFC}"),
               "as plain text, a table is its Markdown and a task's box a box", all.text)

        // Back into Hashbrown: blocks stay blocks, words keep their styles.
        func pasted(_ from: String, through to: String) -> String {
            _ = copy(from, through: to)
            let other = Page("Here\n")
            other.view.setSelectedRange(NSRange(location: 4, length: 0))
            if !other.view.takes(board) { _ = other.view.readSelection(from: board) }
            finishQueuedWork()
            return other.saved
        }
        let whole = pasted("Audit", through: "done")
        for piece in ["Here\n\n# Audit\n", "Read of `main`, **not** run.", "1. First\n2. Second\n", "| one | two |", "```swift\nlet a = 1 < 2\n```", "- [x] done"] {
            expect(whole.contains(piece), "a page pastes another's blocks as they were: \(piece.debugDescription)", whole)
        }
        expect(pasted("not", through: "run") == "Here**not** run\n", "and words with their styles", pasted("not", through: "run"))

        // A link by reference finds its address in its own page: another may define the label differently, or not at all.
        let source = Page("# Links\n\nSee **[the guide][guide]**.\n\n| A |B|\n|---|:---|\n| [guide] |  __bold__ costs $5  |\n\n[guide]: https://source.example\n")
        source.view.setSelectedRange(NSRange(location: 0, length: (source.view.string as NSString).range(of: "[guide]:").location))
        _ = source.view.writeSelection(to: board, types: source.view.writablePasteboardTypes)
        let target = Page("Here\n\n[guide]: https://target.example\n")
        target.view.setSelectedRange(NSRange(location: 4, length: 0))
        _ = target.view.takes(board)
        finishQueuedWork()
        expect(target.saved.contains("[**the guide**](https://source.example)") && target.saved.contains("[guide](https://source.example)"),
               "a link by reference still goes where it went on the page it was copied from", target.saved)
        expect(target.saved.contains("| A |B|\n|---|:---|\n| [guide](https://source.example) |  __bold__ costs $5  |"),
               "copying a table with a reference retains the neighboring cells and separator as written", target.saved)

        let odd = Page("See [Swift][s] and [mine][m].\n\n[s]: https://source.example/Swift_(language)\n[m]: <my file.md>\n")
        odd.view.setSelectedRange(NSRange(location: 0, length: (odd.view.string as NSString).range(of: "[m]:").location))
        _ = odd.view.writeSelection(to: board, types: odd.view.writablePasteboardTypes)
        let other = Page("Here\n")
        other.view.setSelectedRange(NSRange(location: 4, length: 0))
        _ = other.view.takes(board)
        finishQueuedWork()
        expect(other.saved.contains("[Swift](https://source.example/Swift_(language)) and [mine](my%20file.md)."),
               "also when its address has brackets or a space in it", other.saved)

        _ = copy("not", through: "run")
        let plain = Page("Here\n")
        plain.view.setSelectedRange(NSRange(location: 4, length: 0))
        _ = plain.view.readSelection(from: board, type: .string)
        finishQueuedWork()
        expect(plain.saved == "Herenot run\n", "Paste and Match Style leaves the styles out", plain.saved)
    }
}
#endif
