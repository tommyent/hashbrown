#if APP_CHECKS
import AppKit
import SwiftUI
import WebKit

/// The page's real edit path: load Markdown, turn on Edit, type, and read back what would be saved.
/// `scripts/check.sh` builds this with the app's sources and runs it.
@main @MainActor enum AppChecks {
    static var failures = 0

    static func expect(_ ok: Bool, _ label: String, _ detail: @autoclosure () -> String = "") {
        print(ok ? "ok    \(label)" : "FAIL  \(label)\n\(detail())")
        if !ok { failures += 1 }
    }

    static func expectSaved(_ page: Page, _ expected: String, _ label: String) {
        expect(page.saved == expected, label, "expected:\n\(expected)\ngot:\n\(page.saved)")
    }

    /// Lets the app finish what it has put off until the keyboard is idle: the redraw after an Undo, a table
    /// cell going back to styled text, the end of an undo group. What the app does between two key presses.
    ///
    /// It waits for a marker of its own to come round on the main queue, not for a length of time. A hundredth
    /// of a second was nearly always enough, and on a busy Mac sometimes wasn't: the check then looked at a
    /// page before its redraw and called it a disagreement (seed 99, step 10, a Redo; about one run in
    /// twelve, more under load). Three rounds, since work that was put off can put off more.
    static func finishQueuedWork() {
        for _ in 0..<3 {
            var reached = false
            DispatchQueue.main.async { reached = true }
            while !reached { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        }
    }

    /// Undo through things that re-render the page without changing it: Edit off and on, zoom, theme.
    static func checkUndo() {
        let styled = "### \n\n[](#empty)\n\n- [ ] **`release(node)`**\n"
        let roundTrip = Page(styled)
        roundTrip.type("Q", after: "rel")
        expect(roundTrip.saved.hasPrefix("### \n\n[](#empty)\n\n") && roundTrip.saved.contains("relQease"),
               "editing another block keeps empty headings and link labels")
        roundTrip.view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        expect(roundTrip.saved.utf8.elementsEqual(styled.utf8), "deleting a typed letter restores the exact source")
        func windowed(_ markdown: String) -> (Page, UndoManager, NSWindow) {
            let page = Page(markdown)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = page.view
            window.makeFirstResponder(page.view)
            let undo = page.view.undoManager!
            undo.groupsByEvent = false
            undo.beginUndoGrouping()
            page.type("X", after: "Alpha")
            undo.endUndoGrouping()
            return (page, undo, window)
        }
        var (page, undo, window) = windowed("Alpha\n")
        page.controller.setEditing(false)
        page.controller.setEditing(true)
        expect(undo.canUndo, "Edit off and on keeps undo")
        undo.undo()
        expectSaved(page, "Alpha\n", "and undo still works after it")
        undo.redo()
        expectSaved(page, "AlphaX\n", "and redo")

        // A callout exit opens a line that is absent from the saved Markdown. Redrawing used to drop typing undo.
        let original = "Alpha\n\n> [!NOTE]\n> First\n\nOmega\n"
        (page, undo, window) = windowed(original)
        page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)
        if let bitmap = page.view.bitmapImageRepForCachingDisplay(in: page.view.bounds) {
            page.view.cacheDisplay(in: page.view.bounds, to: bitmap)
        }
        guard let note = page.view.subviews.compactMap({ $0 as? CalloutBlockView }).first else {
            return expect(false, "callout available for undo check")
        }
        page.controller.fieldFocused(inTable: true)
        note.focusBody()
        expect(!page.controller.format.inTable, "a callout takes the style menu out of Table")
        guard let body = window.firstResponder as? NSTextView, body !== page.view else {
            return expect(false, "callout has the keyboard for undo check")
        }
        undo.beginUndoGrouping()
        body.insertText("Edited", replacementRange: body.selectedRange())
        body.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        finishQueuedWork()
        undo.endUndoGrouping()
        let edited = "AlphaX\n\n> [!NOTE]\n> Edited\n\nOmega\n"
        expectSaved(page, edited, "the line under the edited callout adds no Markdown")
        page.controller.setEditing(false)
        page.controller.setEditing(true)
        expect(page.controller.caretOnEmptyLine, "the empty editing line survives a redraw")
        undo.undo()
        finishQueuedWork()
        expectSaved(page, original.replacingOccurrences(of: "Alpha", with: "AlphaX"), "undo just the callout")
        undo.undo()
        finishQueuedWork()
        expectSaved(page, original, "undo reaches the typing before the callout")
        undo.redo()
        finishQueuedWork()
        undo.redo()
        finishQueuedWork()
        expectSaved(page, edited, "redo restores both edits after a callout exit")

        // A table or diagram step undone in the same group as typing re-renders the page mid-undo. Clearing the
        // history then used to send the undo round in circles for ever.
        (page, undo, window) = windowed("Alpha\n\n```mermaid\nflowchart TD\nA-->B\n```\n")
        let before = page.saved
        undo.beginUndoGrouping()
        page.type("Y", after: "Alpha")
        if case .code(let id, let language, _)? = page.controller.document.blocks.first(where: { if case .code = $0 { return true }; return false }) {
            page.controller.replaceCode(id: id, language: language, text: "flowchart TD\nA-->C")
        }
        undo.endUndoGrouping()
        undo.undo()
        expect(page.saved == before || page.saved.contains("A-->B"), "undoing a diagram edit grouped with typing finishes", page.saved)
        finishQueuedWork()

        (page, undo, window) = windowed("Alpha\n")
        page.controller.zoom(by: 1.1, anchor: nil)
        page.controller.setTheme(dark: page.controller.theme != .dracula)
        undo.undo()
        expectSaved(page, "Alpha\n", "undo after a zoom and a theme change")

        // After such an Undo the page redraws itself a moment later, not at once. A key that gets in first
        // is typed into the page as it stands, and the redraw keeps it.
        (page, undo, window) = windowed("Alpha\n\n| A | B |\n|---|---|\n| one | two |\n\nBeta\n")
        page.controller.zoom(by: 1.1, anchor: nil)
        undo.undo()
        undo.beginUndoGrouping()
        page.type("Y", after: "Beta")
        undo.endUndoGrouping()
        let typedFirst = page.saved
        finishQueuedWork()
        let redrawn = Page(page.saved)
        expect(typedFirst == "Alpha\n\n| A | B |\n|---|---|\n| one | two |\n\nBetaY\n" && page.saved == typedFirst && page.view.string == redrawn.view.string,
               "a key pressed straight after Undo, before the page has redrawn, is kept, and the page ends as its text says", "\(typedFirst.debugDescription) then \(page.saved.debugDescription); page \(page.view.string.debugDescription)")

        (page, undo, window) = windowed("Alpha\n")
        // ⌘Z goes to the page through the responder chain.
        func pressUndo() { _ = window.firstResponder?.tryToPerform(Selector(("undo:")), with: nil) }
        page.controller.setEditing(false)
        pressUndo()
        expect(page.saved == "AlphaX\n" && page.view.string.hasPrefix("AlphaX"), "⌘Z while reading changes nothing", page.saved)
        page.controller.setEditing(true)
        pressUndo()
        expectSaved(page, "Alpha\n", "and undoes once Edit is back on")
        _ = window

        // With a real document: an undo after an autosave must leave something to autosave. Counting the undo as a
        // new change cancelled it out, and the file kept the undone text through autosave and Quit.
        page = Page("Alpha\n")
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        let document = NSDocument()
        document.addWindowController(NSWindowController(window: window))
        NSDocumentController.shared.addDocument(document)
        window.makeFirstResponder(page.view)
        undo = page.view.undoManager!
        expect(undo === document.undoManager, "the page types into the document's undo history")
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        page.type("X", after: "Alpha")
        undo.endUndoGrouping()
        document.updateChangeCount(.changeAutosaved)
        undo.undo()
        expect(page.saved == "Alpha\n" && document.hasUnautosavedChanges, "an undo after an autosave is autosaved", page.saved)
        document.updateChangeCount(.changeAutosaved)
        undo.redo()
        expect(page.saved.hasPrefix("AlphaX") && document.hasUnautosavedChanges, "and so is the redo", page.saved)
        NSDocumentController.shared.removeDocument(document)
    }

    /// Typing reads only the blocks around each edit. The same edits on a page that reads everything every time
    /// must save the same file, step by step.
    static func checkIncremental() {
        let markdown = """
        # Title

        First paragraph with **bold** and a [link](https://a.example).

        Second paragraph, plain.

        - one
        - two *em*
          1. nested
        - [ ] task

        > quote *one*
        >
        > > inner quote

        | a | b |
        |---|---|
        | 1 | 2 |

        Last paragraph.

        """
        let quick = Page(markdown)
        let whole = Page(markdown)
        whole.controller.readsWholePage = true
        var step = 0
        var diverged = false
        func both(_ action: (Page) -> Void) {
            step += 1
            action(quick)
            action(whole)
            if quick.saved != whole.saved, !diverged {
                diverged = true
                expect(false, "incremental reads match whole-page reads", "step \(step)\nquick:\n\(quick.saved)\nwhole:\n\(whole.saved)")
            }
        }
        func caret(_ page: Page, _ needle: String, offset: Int = 0) {
            let found = (page.view.string as NSString).range(of: needle)
            page.view.setSelectedRange(NSRange(location: found.location + offset, length: 0))
        }
        both { $0.type("X", after: "First") }
        both { $0.pressReturn(after: "with ") }
        both { caret($0, "Second"); $0.view.deleteBackward(nil) }
        both { $0.type("Y", after: "two") }
        both { $0.pressReturn(after: "nested") }
        both { $0.type("added") }
        both { page in
            let text = page.view.string as NSString
            let from = text.range(of: "plain").location
            page.view.setSelectedRange(NSRange(location: from, length: text.range(of: "one").location + 2 - from))
            page.view.deleteBackward(nil)
        }
        both { page in
            page.view.setSelectedRange((page.view.string as NSString).range(of: "quote"))
            page.controller.toggleTrait(.boldFontMask)
        }
        both { $0.type("Z", after: "inner") }
        both { $0.type(NSAttributedString(string: "pasted "), after: "Last ") }
        both { caret($0, "task"); $0.controller.toggleTaskAtCaret() }
        both { caret($0, "Last"); $0.controller.setHeading(2) }
        both { caret($0, "\u{FFFC}"); $0.view.deleteBackward(nil) }
        both { $0.view.setSelectedRange(NSRange(location: 0, length: 0)); $0.type("Start ") }
        both { $0.view.setSelectedRange(NSRange(location: ($0.view.string as NSString).length, length: 0)); $0.type(" end") }
        both { page in
            page.view.setSelectedRange(NSRange(location: 0, length: (page.view.string as NSString).length))
            page.view.deleteBackward(nil)
            page.type("Fresh")
        }
        if !diverged { expect(true, "incremental reads match whole-page reads over \(step) edits") }
        let ids = quick.controller.document.blocks.map(\.id)
        expect(Set(ids).count == ids.count, "and every block id stays unique")
        checkRandomEdits()
    }

    /// Random edits of every kind (typing, deleting, Return, bold, headings, tasks, tables, diagrams, several
    /// ranges at once, undo, redo, re-renders) on a page reading around each edit and one reading everything.
    /// Codex's differential, kept small; seed 99 is the one that found undo looping for ever.
    static func checkRandomEdits() {
        let disagreed = randomEdits(trace: false)
        expect(disagreed.isEmpty, "random edits of every kind agree both ways, and none stalls", disagreed.joined(separator: "; "))
    }

    /// The random edits, run once for each seed. With `trace`, a run that disagrees prints every step that led
    /// to it and what each page held at the end (`--random-edits <times>` runs it over and over, to catch a
    /// disagreement that only shows now and then).
    static func randomEdits(trace: Bool) -> [String] {
        let fixtures = [
            "# Title\n\nAlpha **bold** text.\n\nBeta *italic* text.\n\n- [ ] task one\n- [x] task two\n  7. child\n\n> quote\n>\n> > inner\n\n| A | B |\n|---|---|\n| one | two |\n\n```mermaid\nflowchart TD\nA-->B\n```\n\nLast end.\n",
            "---\ntitle: Sample\n---\n\nSetext title\n===\n\nIntro\n\n> Heading\n> ---\n>\n> quote\n\n7. alpha\n8. beta\n\n![alt](missing.png)\n\nEnd.\n",
            (0..<30).map { "Paragraph \($0) has **bold** and `code`.\n\n" }.joined()]
        var disagreed: [String] = []
        for seed in [7, 42, 99, 126] as [UInt64] {
            let fixture = fixtures[Int(seed % 3)]
            let pages = [Page(fixture), Page(fixture)]
            pages[1].controller.readsWholePage = true
            let windows = pages.map { page -> NSWindow in
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
                window.contentView = page.view
                window.makeFirstResponder(page.view)
                return window
            }
            var state = seed
            func next(_ n: Int) -> Int { state = state &* 6364136223846793005 &+ 1442695040888963407; return Int((state >> 32) % UInt64(max(n, 1))) }
            var steps: [String] = []
            for step in 0..<50 {
                let length = pages[0].view.string.utf16.count
                let op = next(15), at = next(length + 1), count = next(min(50, length - at) + 1)
                let text = ["x", " ", "\n", "paste\n\nnew", "*literal*", "\\", "Z"][next(7)]
                defer {
                    if trace {
                        let undo = pages.map { page -> String in
                            let manager = page.view.undoManager
                            return "level \(manager?.groupingLevel ?? -1) undo \(manager?.canUndo == true ? "y" : "n") redo \(manager?.canRedo == true ? "y" : "n") \(page.saved.utf8.count)b"
                        }
                        steps.append("step \(step) op \(op) at \(at) count \(count) text \(text.debugDescription) | quick: \(undo[0]) | whole: \(undo[1])")
                    }
                }
                for page in pages {
                    let view = page.view, controller = page.controller
                    let range = NSRange(location: at, length: count)
                    view.setSelectedRange(range)
                    switch op {
                    case 0: view.insertText(text, replacementRange: NSRange(location: at, length: 0))
                    case 1: view.deleteBackward(nil)
                    case 2: view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                    case 3: controller.toggleTrait(.boldFontMask)
                    case 4: view.undo(nil)
                    case 5: view.redo(nil)
                    case 6: view.insertText(text, replacementRange: range)
                    case 7: controller.setHeading(step % 4)
                    case 8: controller.toggleTaskAtCaret()
                    case 9: controller.setEditing(false); view.undo(nil); controller.setEditing(true); controller.rebuild(keepUndo: true)
                    case 10:
                        if case .table(let id, let align, let header, var rows)? = controller.document.blocks.first(where: { if case .table = $0 { return true }; return false }), !rows.isEmpty, !rows[0].isEmpty {
                            rows[0][0] = MDCell(inlines: [.text("table\(step)")])
                            controller.replaceTable(id: id, align: align, header: header, rows: rows)
                        }
                    case 11:
                        if case .code(let id, let language, _)? = controller.document.blocks.first(where: { if case .code(_, "mermaid", _) = $0 { return true }; return false }) {
                            controller.replaceCode(id: id, language: language, text: "flowchart TD\nA[step\(step)]-->B")
                        }
                    case 12:
                        if length > 4 {
                            let ranges = [NSValue(range: NSRange(location: 0, length: 1)), NSValue(range: NSRange(location: length - 2, length: 1))]
                            if view.shouldChangeText(inRanges: ranges, replacementStrings: ["A", "B"]) {
                                view.textStorage!.replaceCharacters(in: NSRange(location: length - 2, length: 1), with: "B")
                                view.textStorage!.replaceCharacters(in: NSRange(location: 0, length: 1), with: "A")
                                view.didChangeText()
                            }
                        }
                    case 13: view.insertText(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 17)]), replacementRange: range)
                    default: controller.rebuild(keepUndo: true)
                    }
                    // What the app does between two key presses: finish the work queued by this one.
                    finishQueuedWork()
                }
                if pages[0].saved != pages[1].saved || pages[0].view.string != pages[1].view.string {
                    // What disagrees, and both pages in full: a seed alone doesn't say what went wrong.
                    let what = "saved \(pages[0].saved == pages[1].saved ? "the same" : "differs"), page text \(pages[0].view.string == pages[1].view.string ? "the same" : "differs")"
                    let texts = zip(["reading around the edit", "reading the whole page"], pages).map { name, page in
                        "\(name) saved \(page.saved.debugDescription)\n\(name) shows \(page.view.string.debugDescription)"
                    }
                    disagreed.append("seed \(seed) step \(step) op \(op): \(what)\n" + texts.joined(separator: "\n"))
                    if trace {
                        print("DISAGREED seed \(seed) step \(step) op \(op): \(what)")
                        steps.forEach { print("  " + $0) }
                        texts.forEach { print($0) }
                        // Whether it was only work still queued: give it a fifth of a second and look again.
                        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                        print("AFTER WAITING: saved \(pages[0].saved == pages[1].saved ? "the same" : "differs"), page text \(pages[0].view.string == pages[1].view.string ? "the same" : "differs")")
                    }
                    break
                }
            }
            _ = windows
        }
        return disagreed
    }

    static func checkTypedBold() {
        func type(_ keys: String, in page: Page) {
            for key in keys { page.type(String(key)) }
        }
        let page = Page("Before after.\n\n_Keep this._\n")
        page.view.setSelectedRange(NSRange(location: 7, length: 0))
        type("**bold 🥔*", in: page)
        expect(page.view.string.hasPrefix("Before **bold 🥔*after."), "the first closing star stays visible")
        page.view.insertText("*", replacementRange: NSRange(location: NSNotFound, length: 0))
        let font = page.view.textStorage?.attribute(.font, at: 7, effectiveRange: nil) as? NSFont
        expect(page.view.string.hasPrefix("Before bold 🥔after.") && font.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true,
               "the final star replaces the markers with bold text", page.view.string)
        expectSaved(page, "Before **bold 🥔**after.\n\n_Keep this._\n", "bold saves as Markdown and leaves other blocks untouched")
        type(" and ", in: page)
        expectSaved(page, "Before **bold 🥔** and after.\n\n_Keep this._\n", "typing resumes after the bold words in the surrounding style")
        let span = (page.view.string as NSString).range(of: "bold 🥔")
        for clear in [false, true] {
            let reopened = Page(page.saved)
            reopened.view.setSelectedRange(span)
            if clear { reopened.controller.clearFormatting() } else { reopened.controller.toggleTrait(.boldFontMask) }
            expectSaved(reopened, "Before bold 🥔 and after.\n\n_Keep this._\n", clear ? "Clear Formatting removes bold" : "⌘B removes bold across font changes")
        }

        let literal = Page("")
        type("\\**bold**", in: literal)
        expect(literal.view.string == "**bold**\n" && Page(literal.saved).view.string == literal.view.string,
               "a backslash keeps the stars literal through save and reopen", literal.saved)
        for source in ["`tick`\n", "Try <code>tick</code>.\n", "```\ntick\n```\n"] {
            let code = Page(source)
            code.type("**bold*", after: "ti")
            code.type("*")
            expect(code.view.string.contains("ti**bold**ck"), "code keeps typed stars", code.saved)
        }
        for keys in ["****", "** space**", "**space **", "***three***", "before `**example**`"] {
            let plain = Page("")
            type(keys, in: plain)
            expect(plain.view.string == keys + "\n", "incomplete or non-bold markers stay literal", plain.view.string)
        }
        let heading = Page("")
        type("# **Title** here", in: heading)
        expectSaved(heading, "# **Title** here\n", "the heading and bold shortcuts work together")

        let item = Page("- Try it\n")
        item.type(" **this*", after: "Try")
        let window = NSWindow(contentRect: item.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = item.view
        window.makeFirstResponder(item.view)
        let undo = item.view.undoManager!
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        item.type("*")
        undo.endUndoGrouping()
        expectSaved(item, "- Try **this** it\n", "a list item keeps its marker")
        undo.undo()
        expect(item.view.string.contains("Try **this* it"), "Undo restores the text before the closing keystroke", item.view.string)
        undo.redo()
        expectSaved(item, "- Try **this** it\n", "Redo restores bold")
    }

    /// The Notion-like editing: Markdown typed on the page, block styles, lists, inserting, dropping and pasting.
    static func checkBlocks() {
        func typed(_ keys: [String], into markdown: String = "") -> Page {
            let page = Page(markdown)
            page.view.setSelectedRange(NSRange(location: 0, length: 0))
            for key in keys {
                if key == "\n" { page.view.doCommand(by: #selector(NSResponder.insertNewline(_:))) } else { page.type(key) }
            }
            return page
        }
        func caret(_ page: Page, _ needle: String, offset: Int = 0) {
            page.view.setSelectedRange(NSRange(location: (page.view.string as NSString).range(of: needle).location + offset, length: 0))
        }
        func press(_ page: Page, _ command: Selector) { page.view.doCommand(by: command) }

        expectSaved(typed(["#", " ", "Title"]), "# Title\n", "# and a space starts a heading")
        expectSaved(typed(["##", " "], into: "Hello\n"), "## Hello\n", "## and a space before a paragraph makes it a heading")
        expectSaved(typed(["-", " ", "one", "\n", "two"]), "- one\n- two\n", "- and a space starts a list, and Return goes on with it")
        expectSaved(typed(["1.", " ", "one", "\n", "two"]), "1. one\n2. two\n", "1. and a space starts a numbered list")
        expectSaved(typed(["[]", " ", "todo"]), "- [ ] todo\n", "[] and a space starts a task list")
        expectSaved(typed(["-", " ", "[]", " ", "todo"]), "- [ ] todo\n", "[] at the start of a list item makes it a task")
        expectSaved(typed([">", " ", "quoted"]), "> quoted\n", "> and a space starts a quote")
        expectSaved(typed(["```swift", "\n", "let a = 1"]), "```swift\nlet a = 1\n```\n", "``` and Return starts a code block")
        expectSaved(typed(["---", "\n", "After"]), "---\n\nAfter\n", "--- and Return makes a divider, with a line to type on under it")
        expectSaved(typed(["a", " ", "#", " ", "b"]), "a # b\n", "a # in the middle of a line is just a #")
        expectSaved(typed(["#hashtag", " ", "x"]), "\\#hashtag x\n", "and so is one with a word straight after it")

        // The slash list: what's typed after / narrows it, and Return makes the first match.
        expectSaved(typed(["/", "h", "2", "\n", "Head"]), "## Head\n", "/h2 and Return starts a second-level heading")
        expectSaved(typed(["/", "h6", "\n", "Small"]), "###### Small\n", "/h6 starts a sixth-level heading")
        expectSaved(typed(["/", "code", "\n", "a", "\n", "/", "h2", "\n", "Next"]),
                    "```\na\n```\n\n## Next\n", "Return at the end of code lets the next slash start a heading")
        let snippet = typed(["/", "code", "\n", "a/b"])
        caret(snippet, "a/b", offset: 1)
        press(snippet, #selector(NSResponder.cancelOperation(_:)))
        snippet.type("/")
        expect(snippet.controller.slashList?.isHidden == false && snippet.saved == "```\na/b\n```\n\n/\n",
               "Escape from inside code leaves it intact and opens the next line for a command", snippet.saved)
        let gap = Page("> [!IMPORTANT]\n> First\n\n> [!WARNING]\n> Last\n")
        if let first = gap.controller.shown.order.first {
            gap.view.setSelectedRange(NSRange(location: NSMaxRange(first.range), length: 0))
            gap.type("/")
            gap.type("caution")
            press(gap, #selector(NSResponder.insertNewline(_:)))
        }
        expectSaved(gap, "> [!IMPORTANT]\n> First\n\n> [!CAUTION]\n> Write here.\n\n> [!WARNING]\n> Last\n",
                    "a slash between callouts inserts in the gap")
        expectSaved(typed(["/", "today", "\n"]), SlashCommand.dateText(Date()) + "\n", "/today inserts the local calendar date")
        for name in ["link", "file", "bookmark", "page", "date"] {
            expect(SlashCommand.matching(name).first?.title.lowercased().contains(name) == true, "/\(name) finds its command")
        }
        expect((try? SlashCommand.bookmark("javascript:alert(1)")) == nil, "bookmarks require a web address")
        do {
            let address = "https://example.org/view?a=1&b=2"
            guard let block = try? SlashCommand.bookmark(address) else { return expect(false, "web block accepted") }
            let page = Page("")
            _ = page.controller.insert([block])
            let saved = page.saved
            let reopened = Page(saved + "\nAfter\n")
            reopened.type("!", after: "After")
            expect(saved.contains("a=1&amp;b=2") && saved.contains("<blockquote>") && reopened.saved == saved + "\nAfter!\n", "web block survives a save", reopened.saved)
        }
        let noFiles = typed(["@"])
        expect(noFiles.controller.slashList?.commands.last?.title == "Link to File…" && noFiles.controller.slashList?.selected == nil, "bare @ offers a file picker without hijacking Return")
        expectSaved(typed(["/", "t", "o", "d", "o", "\n", "buy milk"]), "- [ ] buy milk\n", "/todo starts a task")
        expectSaved(typed(["/", "h", "r", "\n", "After"]), "---\n\nAfter\n", "/hr makes a divider")
        expect(typed(["/", "t", "a", "b", "\n"]).saved.hasPrefix("| Column 1 | Column 2 | Column 3 |"), "/tab makes a table")
        expectSaved(typed(["/", "z", "z", "\n", "x"]), "/zz\n\nx\n", "a slash with no match is just text")
        expectSaved(typed(["/", "h", "1", " ", "x"]), "/h1 x\n", "and a space ends the list without choosing")
        expect(SlashCommand.matching("h").prefix(4).map(\.title) == ["Heading 1", "Heading 2", "Heading 3", "Heading 4"]
               && SlashCommand.matching("heading2").first?.title == "Heading 2" && SlashCommand.matching("code").first?.title == "Code Block"
               && SlashCommand.matching("call").map(\.title).contains("Note Callout") && SlashCommand.matching("").count == SlashCommand.all.count,
               "the list is found by name, by short name and by part of a name", "\(SlashCommand.matching("h").map(\.title))")
        let chosen = typed(["/", "h"])
        chosen.view.doCommand(by: #selector(NSResponder.moveDown(_:)))
        chosen.view.doCommand(by: #selector(NSResponder.moveDown(_:)))
        chosen.view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        chosen.type("Third")
        expectSaved(chosen, "### Third\n", "the arrow keys choose from the list")
        let closed = typed(["/", "h"])
        closed.view.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        closed.view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        expect(closed.saved.hasPrefix("/h") && closed.controller.slashList == nil, "Escape closes it and leaves what was typed", closed.saved)
        // The list is a view on the page that a re-render doesn't know about: it has to go when the page is redrawn.
        let redrawn = typed(["/", "h"])
        expect(redrawn.controller.slashList != nil, "the list shows while a slash is being typed")
        // What a zoom, a theme change or a reload does. (Zoom itself is remembered between runs and stops at its limit.)
        redrawn.controller.rebuild(keepUndo: true)
        expect(redrawn.controller.slashList == nil && redrawn.controller.slashStart == nil, "a re-render closes the list")
        let left = typed(["/", "h"])
        left.controller.setEditing(false)
        expect(left.controller.slashList == nil && !left.view.subviews.contains { $0 is SlashList }, "turning Edit off closes the list")
        left.view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        expectSaved(left, "/h\n", "and Return while reading then changes nothing")
        // Return with the list open picks; with it closed by a space, Return is an ordinary Return again.
        expectSaved(typed(["/", "h", "1", " ", "x", "\n", "y"]), "/h1 x\n\ny\n", "Return after the list has closed starts a paragraph")
        let undone = typed(["/", "h", "2", "\n", "Head"])
        let slashWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let picked = Page("Keep\n")
        slashWindow.contentView = picked.view
        slashWindow.makeFirstResponder(picked.view)
        picked.view.undoManager!.groupsByEvent = false
        picked.view.undoManager!.beginUndoGrouping()
        picked.pressReturn(after: "Keep")
        for key in ["/", "h", "2"] { picked.type(key) }
        picked.view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        picked.type("Head")
        picked.view.undoManager!.endUndoGrouping()
        expectSaved(picked, "Keep\n\n## Head\n", "a heading picked from the list, in a window with undo")
        picked.view.undoManager!.undo()
        expectSaved(picked, "Keep\n", "and undo takes the heading and the slash back out")
        _ = (undone, slashWindow)

        var page = Page("- a\n- b\n- c\n")
        caret(page, "b")
        page.controller.setHeading(2)
        expectSaved(page, "- a\n\n## b\n\n- c\n", "a list item can become a heading")

        page = Page("Text\n")
        page.pressReturn(after: "Text")
        page.controller.setHeading(2)
        page.type("Head")
        expectSaved(page, "Text\n\n## Head\n", "a heading chosen on an empty line is what's typed next")
        expect(page.controller.format.style == .heading(2), "and the edit bar says so", "\(String(describing: page.controller.format.style))")

        page = Page("One\n\nTwo\n\nThree\n")
        page.view.setSelectedRange(NSRange(location: 1, length: 6))
        page.controller.setStyle(.bullets)
        expectSaved(page, "- One\n- Two\n\nThree\n", "selected paragraphs become one list")
        page.view.setSelectedRange(NSRange(location: 4, length: 6))
        page.controller.setStyle(.bullets)
        expectSaved(page, "One\n\nTwo\n\nThree\n", "and choosing the list again makes them paragraphs")

        page = Page("- a\n- b\n- c\n")
        caret(page, "b")
        page.controller.setStyle(.tasks)
        expectSaved(page, "- a\n- [ ] b\n- c\n", "one item of a list can become a task, and the list stays one list")
        page.controller.setStyle(.numbers)
        expectSaved(page, "- a\n\n1. b\n\n- c\n", "a numbered item in a bulleted list is a list of its own")

        page = Page("Alpha\n\nBeta\n")
        caret(page, "Beta")
        page.controller.setStyle(.quote)
        expectSaved(page, "Alpha\n\n> Beta\n", "Quote goes round the caret's block")
        page.controller.setStyle(.quote)
        expectSaved(page, "Alpha\n\nBeta\n", "and comes off again")
        page.controller.setStyle(.code)
        expectSaved(page, "Alpha\n\n```\nBeta\n```\n", "a paragraph can become a code block")
        page.controller.setStyle(.code)
        expectSaved(page, "Alpha\n\nBeta\n", "and back")

        page = Page("- a\n- b\n- c\n")
        caret(page, "b")
        press(page, #selector(NSResponder.insertTab(_:)))
        expectSaved(page, "- a\n  - b\n- c\n", "Tab moves a list item in")
        page.type("X")
        expectSaved(page, "- a\n  - Xb\n- c\n", "with the caret still in it")
        press(page, #selector(NSResponder.insertBacktab(_:)))
        expectSaved(page, "- a\n- Xb\n- c\n", "and Shift-Tab moves it out")
        caret(page, "Xb")
        press(page, #selector(NSResponder.deleteBackward(_:)))
        expectSaved(page, "- a\n\nXb\n\n- c\n", "Backspace at the start of a list item makes it a paragraph")
        page = Page("## Title\n")
        page.view.setSelectedRange(NSRange(location: 0, length: 0))
        press(page, #selector(NSResponder.deleteBackward(_:)))
        expectSaved(page, "Title\n", "and at the start of a heading too")

        // Inserting, and undoing it. A table is a view on the page: its block has to come back with it.
        page = Page("Intro\n")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        window.makeFirstResponder(page.view)
        let undo = page.view.undoManager!
        undo.groupsByEvent = false
        caret(page, "Intro", offset: 5)
        undo.beginUndoGrouping()
        page.controller.insert(.table)
        undo.endUndoGrouping()
        let table = "Intro\n\n| Column 1 | Column 2 | Column 3 |\n| --- | --- | --- |\n|  |  |  |\n|  |  |  |\n"
        expectSaved(page, table, "Insert Table adds a table under the caret's block")
        undo.undo()
        expectSaved(page, "Intro\n", "undo takes it out")
        undo.redo()
        expectSaved(page, table, "and redo puts it back, cells and all")

        page = Page("Before.\n\n| a | b |\n|---|---|\n| 1 | 2 |\n")
        window.contentView = page.view
        window.makeFirstResponder(page.view)
        page.view.undoManager!.groupsByEvent = false
        page.view.undoManager!.beginUndoGrouping()
        page.view.setSelectedRange(NSRange(location: 0, length: (page.view.string as NSString).length))
        page.view.deleteBackward(nil)
        page.view.undoManager!.endUndoGrouping()
        expectSaved(page, "", "deleting a page with a table in it")
        page.view.undoManager!.undo()
        expectSaved(page, "Before.\n\n| a | b |\n|---|---|\n| 1 | 2 |\n", "and undo brings the table back into the file, not just onto the page")

        let html = "Before.\n\n<p align=\"center\">\n  <IMG src=a.png   width=40>\n</p>\n\n<details>\n<summary>More</summary>\n\nFolded **Markdown**.\n\n</details>\n"
        page = Page(html)
        window.contentView = page.view
        window.makeFirstResponder(page.view)
        page.view.undoManager!.groupsByEvent = false
        page.view.undoManager!.beginUndoGrouping()
        page.view.setSelectedRange(NSRange(location: 0, length: (page.view.string as NSString).length))
        page.view.deleteBackward(nil)
        page.view.undoManager!.endUndoGrouping()
        expectSaved(page, "", "deleting a page with HTML in it")
        page.view.undoManager!.undo()
        expectSaved(page, html, "and undo brings the HTML back as it was written")

        page = Page("Intro\n\nNext\n")
        caret(page, "Intro", offset: 5)
        page.type(" ")
        let unarmed = page.saved
        page.controller.toggleTrait(.boldFontMask)
        expect(page.saved == unarmed, "Bold with nothing selected changes nothing yet")
        page.type("big")
        expectSaved(page, "Intro **big**\n\nNext\n", "and the words typed next are bold")
        page.controller.toggleTrait(.boldFontMask)
        page.type(" again")
        expectSaved(page, "Intro **big** again\n\nNext\n", "until Bold is picked again")

        page = Page("Intro\n")
        caret(page, "Intro", offset: 5)
        page.controller.insert(.divider)
        page.type("Next")
        page.controller.insert(.code)
        page.type("x = 1")
        page.controller.insert(.note)
        expectSaved(page, "Intro\n\n---\n\nNext\n\n```\nx = 1\n```\n\n> [!NOTE]\n> Write here.\n", "a divider, a code block and a callout go in under the caret")
        if let window = page.view.window {
            let editor = window.firstResponder as? NSTextView
            expect(editor?.isFieldEditor == true && editor?.selectedRange().length == "Write here.".count,
                   "and the caret is in the new callout, its starter words selected", "\(String(describing: window.firstResponder))")
        }
        if case .callout(let id, let kind, let title, _)? = page.controller.document.blocks.last {
            page.controller.replace(.callout(id: id, kind: kind, title: title, blocks: MarkdownParser.parse("Mind the **gap**.")), name: "Edit Callout")
        }
        expect(page.saved.hasSuffix("> [!NOTE]\n> Mind the **gap**.\n"), "a callout's text can be edited on the page", page.saved)

        // Links and dropped files.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hashbrown-drop-\(UUID().uuidString)").resolvingSymlinksInPath()
        let docs = folder.appendingPathComponent("docs", isDirectory: true)
        try? FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let picture = folder.appendingPathComponent("My Shot (1).png")
        try? Data("png".utf8).write(to: picture)
        page = Page("See \n")
        page.controller.baseURL = docs
        expect(page.controller.linkPath(to: docs.appendingPathComponent("sub/a b.md")) == "sub/a%20b.md", "a link to a file below the page's folder is relative, with its space encoded")
        expect(page.controller.linkPath(to: folder.appendingPathComponent("other/x.md")) == "../other/x.md", "and one beside the folder climbs out of it")
        _ = page.controller.drop([URL(string: "https://example.com/a")!], titles: ["Example"], at: 4)
        expectSaved(page, "See [Example](https://example.com/a)\n", "a web address dropped on the page is a link named by its title")
        page.type(" more")
        expectSaved(page, "See [Example](https://example.com/a) more\n", "and what's typed after it isn't part of the link")
        _ = page.controller.drop([picture, docs.appendingPathComponent("guide.md")], titles: [], at: (page.view.string as NSString).length - 1)
        expect(page.saved.contains("[guide](guide.md)") && page.saved.contains("![My Shot (1)](images/My%20Shot%20%281%29.png)"), "a dropped file is a link, and a dropped picture a picture", page.saved)
        expect(FileManager.default.fileExists(atPath: docs.appendingPathComponent("images/My Shot (1).png").path), "a picture from outside the page's folder is copied into images beside it")
        expect(LinkCheck.localIssues(in: page.controller.document, base: docs).map(\.link.target) == ["guide.md"], "the copied picture's link works, and the missing file's is reported", "\(LinkCheck.localIssues(in: page.controller.document, base: docs))")
        page.controller.workspaceFolders = [folder]
        _ = page.controller.drop([picture], titles: [], at: 0)
        expect(page.saved.contains("](../My%20Shot%20%281%29.png)"), "a picture inside the sidebar's folders is linked where it is", page.saved)

        page = Page("")
        page.view.setSelectedRange(NSRange(location: 0, length: 0))
        expect(page.controller.paste("# Head\n\n- a\n- b\n"), "Markdown with structure pastes as blocks")
        expectSaved(page, "# Head\n\n- a\n- b\n", "and saves as it was written")
        expect(!page.controller.paste("just words"), "a plain line is left to the usual paste")
        page = Page("Read the docs here.\n")
        page.view.setSelectedRange((page.view.string as NSString).range(of: "docs"))
        expect(page.controller.paste("https://example.com/docs"), "a web address pasted over a selection")
        expectSaved(page, "Read the [docs](https://example.com/docs) here.\n", "links it")
        // Sol's review, 6: a line with links by reference pastes as those links, read with the page's definitions,
        // with the spaces around it, and one with a label nothing defines as written.
        page = Page("Intro.\n\n[x]: https://example.com\n")
        page.view.setSelectedRange(NSRange(location: ("Intro" as NSString).length, length: 0))
        expect(page.controller.paste(" see [docs][x] and [y][missing] "), "a line with a link by reference pastes as that link")
        expectSaved(page, "Intro see [docs][x] and [y][missing] .\n\n[x]: https://example.com\n", "and saves as it was written")
        let pastedLink = (page.view.string as NSString).range(of: "docs")
        expect(pastedLink.location != NSNotFound && page.view.textStorage?.attribute(.link, at: pastedLink.location, effectiveRange: nil) as? String == "https://example.com",
               "and goes where the page's definition says")

        // Table rows.
        var saved: [[MDCell]] = []
        let cells = { (texts: [String]) in texts.map { MDCell(inlines: [.text($0)]) } }
        let grid = TableBlockView(blockID: UUID(), align: [.left, .left], header: cells(["a", "b"]), rows: [cells(["1", "2"])], theme: .paper, zoom: 1, editable: true)
        grid.onChange = { _, _, rows in saved = rows }
        grid.insertRow(at: 1)
        expect(saved.map { $0.map(\.plain) } == [["1", "2"], ["", ""]], "a table can grow a row", "\(saved)")
        grid.insertRow(at: 0)
        expect(saved.count == 3 && saved[0].allSatisfy { $0.plain.isEmpty }, "above any row but the header")

        // The margin's marks against the last commit.
        page = Page("# Title\n\nKept.\n\nNew here.\n\nChanged now.\n")
        page.controller.headBlocks = MDDocument.parse("# Title\n\nGone.\n\nKept.\n\nChanged then.\n").blocks.map { MarkdownSerializer.serialize([$0]) }
        page.controller.compareWithHead()
        let ids = page.controller.document.blocks.map(\.id.uuidString)
        expect(page.controller.changes.count == 2 && page.controller.changes[ids[2]] == .added && page.controller.changes[ids[3]] == .modified
               && page.controller.removedBefore == [ids[1]], "blocks are marked added, changed, or after something removed",
               "\(page.controller.changes) \(page.controller.removedBefore)")
        let positions = ids[1...3].compactMap { id in page.controller.shown.order.first { $0.id == id }?.range.location }
        page.view.setSelectedRange(NSRange(location: 0, length: 0))
        expect(positions.count == 3 && page.controller.jumpToChange(1) == positions[0]
               && page.controller.jumpToChange(1) == positions[1]
               && page.controller.jumpToChange(1) == positions[2]
               && page.controller.jumpToChange(1) == positions[0]
               && page.controller.jumpToChange(-1) == positions[2],
               "next and previous change follow margin marks and wrap without opening Compare")
        _ = window
    }

    /// A twelve-column sample audit table for the wide-table checks.
    static let auditWideTable = """
        | ID | Finding | Category | Severity | Where | What I saw in some detail, written as a long sentence that an agent would produce | Fix suggestion | Effort | Owner | Status | Commit | Notes |
        |---:|---------|----------|----------|-------|------------------------------------------------------------------------------------|----------------|:------:|-------|--------|--------|-------|
        | 1 | Trail marker label wraps | Visual | Medium | Map | At the narrow preview width, the label under the north trail marker wraps onto a third line and overlaps the legend | Widen the marker label | S | reviewer | open | `abcdef0` | See `examples/trail-marker.png` |
        | 2 | Table clips on the right | Works poorly | Medium | Page | A table with twelve columns is wider than the page and there is no hint that it scrolls | Add an edge fade | S | coder | open | `abcdef0` | https://example.com/a/very/long/url/that/does/not/break/anywhere/at/all/index.html |
        | 3 | Supercalifragilisticexpialidocious_identifier_without_breaks_in_a_cell | Broken | Low | Page | Short | None | L | — | closed | `abcdef0` | 日本語のテキスト and emoji 🎉 |
        """

    @MainActor static func auditTable(_ markdown: String = auditWideTable, editable: Bool = false) -> TableBlockView? {
        guard case .table(let id, let align, let header, let rows)? = MDDocument.parse(markdown).blocks.first else { return nil }
        return TableBlockView(blockID: id, align: align, header: header, rows: rows, theme: .paper, zoom: 1, editable: editable)
    }

    /// A table wider than the page (Fable F2): its columns are as wide as what they hold, a column of short values
    /// narrow and one of sentences wide enough to read, not all one width; it starts at the text's margin when there's
    /// room to its right; a fade at an edge says there's more that side; and its header row stays in view while the
    /// page scrolls past a tall table.
    @MainActor static func checkWideTableReads() {
        guard let table = auditTable() else { return expect(false, "the audit's table parses") }
        table.layout(width: table.preferredWidth(column: 640, limit: 900))
        let widths = table.columnWidths
        expect(widths.count == 12 && widths[0] < 60 && widths[5] >= 2.5 * widths[0] && widths[5] >= 200,
               "a column of short values is narrow and a column of sentences wide enough to read", "\(widths.map { Int($0) })")
        func fields(_ view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? fields($0) } }
        let rows = fields(table).filter { $0.tag / 1000 == 1 }
        let tallest = rows.map(\.frame.height).max() ?? 0
        expect(tallest < 6 * HBMetrics.body(1) * 1.4, "and its rows are a few lines tall, not nine", "\(tallest)")

        let cell = ViewCell(view: NSView())
        let page = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 400))
        expect(cell.hostedFrame(for: NSRect(x: 100, y: 0, width: 600, height: 50), in: page, width: 700).minX == 100,
               "a table wider than the column starts at the text's margin when there's room to its right")
        expect(cell.hostedFrame(for: NSRect(x: 100, y: 0, width: 600, height: 50), in: page, width: 950).minX == 34,
               "and moves left only as far as it has to", "\(cell.hostedFrame(for: NSRect(x: 100, y: 0, width: 600, height: 50), in: page, width: 950))")

        expect(table.fades == (false, true), "a table cut off at the right fades out there", "\(table.fades)")
        table.scroll.contentView.scroll(to: NSPoint(x: table.columnWidths.reduce(0, +), y: 0))
        table.scroll.reflectScrolledClipView(table.scroll.contentView)
        finishQueuedWork()
        expect(table.fades == (true, false), "and scrolled to its end, at the left instead", "\(table.fades)")

        let tall = auditTable("| Key | Value |\n|---|---|\n" + (1...40).map { "| k\($0) | v\($0) |" }.joined(separator: "\n"))!
        tall.layout(width: 400)
        let header = fields(tall).filter { $0.tag / 1000 == 0 }
        let top = header.first?.frame.minY ?? 0
        tall.pinHeader(visibleTop: 500)
        let pinned = header.first?.frame.minY ?? 0
        tall.pinHeader(visibleTop: 0)
        let back = header.first?.frame.minY ?? 0
        tall.pinHeader(visibleTop: 100_000)
        let end = header.first?.frame.maxY ?? 0
        expect(pinned >= 500 && pinned < 520 && back == top && end <= tall.fittingHeight, "a tall table's header row stays at the top of the part in view, and stops at its end",
               "top \(top), pinned \(pinned), back \(back), end \(end) of \(tall.fittingHeight)")
    }

    /// A pinned header stays inside its table when the rows are laid out again at another width, and goes where the
    /// page's view of the table puts it then (Sol, round 3: pinned at the end at 380 points and laid out at 1,000, the
    /// header ended at 3,936 in a table 1,454 tall, until the page next scrolled).
    @MainActor static func checkPinnedHeaderAfterResize() {
        let prose = "a sentence of prose long enough to wrap onto several lines in a narrow column"
        // Six columns of prose: squeezed to their 120-point floor at 380, as wide as they want at 2,400.
        func table() -> TableBlockView? {
            let line = "| k | " + Array(repeating: "\(prose).", count: 6).joined(separator: " | ") + " |"
            return auditTable("| Key | A | B | C | D | E | F |\n|---|---|---|---|---|---|---|\n" + Array(repeating: line, count: 30).joined(separator: "\n"))
        }
        func header(_ table: TableBlockView) -> NSRect {
            func fields(_ view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? fields($0) } }
            return fields(table).first { $0.tag == 0 }?.frame ?? .zero
        }
        guard let alone = table() else { return expect(false, "the tall table parses") }
        alone.layout(width: 380)
        let narrow = alone.fittingHeight
        alone.pinHeader(visibleTop: 100_000)
        alone.layout(width: 2400)
        expect(narrow > 2 * alone.fittingHeight && header(alone).maxY <= alone.fittingHeight,
               "a header pinned at a table's end stays inside it when the rows reflow shorter",
               "header ends at \(header(alone).maxY), table \(narrow) then \(alone.fittingHeight) tall")

        // On a page that's scrolled into the table, the width changes under it at the same offset.
        final class Flipped: NSView { override var isFlipped: Bool { true } }
        guard let placed = table() else { return }
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 1100, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 1100, height: 600))
        let page = Flipped(frame: NSRect(x: 0, y: 0, width: 1100, height: 20_000))
        scroll.documentView = page
        window.contentView = scroll
        placed.layout(width: 2400)
        placed.frame.origin = NSPoint(x: 0, y: 200)
        page.addSubview(placed)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 200 + 3000))
        let wide = (end: header(placed).maxY, height: placed.fittingHeight)
        placed.layout(width: 380)
        let top = header(placed).minY
        expect(wide.height < 3000 && wide.end <= wide.height && placed.fittingHeight > 3600 && top >= 3000 && top < 3020,
               "and when they reflow taller, it's at the top of the part of the page in view",
               "ended at \(wide.end) of \(wide.height) when wide; at \(top) of \(placed.fittingHeight), with 3000 at the top of the view")
    }

    /// In Edit, the strips above and below a table, where its column and row buttons are, aren't drawn as rows (Fable
    /// F19, Astra F14): no header shade, column lines or border there, only around the table's own rows.
    @MainActor static func checkTableEditStrips() {
        guard let table = auditTable("| Name | Qty | Price |\n|---|--:|--:|\n| Potato | 4 | $1.20 |\n| Onion | 1 | $0.60 |", editable: true) else { return }
        table.layout(width: 400)
        func grids(_ view: NSView) -> [TableGrid] { view.subviews.flatMap { ($0 as? TableGrid).map { [$0] } ?? grids($0) } }
        guard let grid = grids(table).first, let edge = grid.columnEdges.first, let last = grid.rowEdges.last,
              let bitmap = grid.bitmapImageRepForCachingDisplay(in: grid.bounds) else { return expect(false, "an editable table has its grid") }
        grid.cacheDisplay(in: grid.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / grid.bounds.width
        func drawn(_ x: CGFloat, _ y: CGFloat) -> Bool { (bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.alphaComponent ?? 0) > 0.05 }
        let top = grid.controlTop / 2, bottom = (last + grid.bounds.height) / 2
        let left = grid.leftRail + 0.6
        expect(!drawn(edge, top) && !drawn(edge, bottom) && !drawn(grid.bounds.width / 3, top) && !drawn(left, top),
               "an editable table's control strips have no column lines, header shade or border",
               "line above \(drawn(edge, top)), below \(drawn(edge, bottom)), shade \(drawn(grid.bounds.width / 3, top)), border \(drawn(left, top))")
        expect(drawn(edge, (grid.controlTop + last) / 2) && drawn(left, (grid.controlTop + last) / 2), "and its rows still have their lines and border")
    }

    /// Editing a table (Fable F19): the style menu says "Table" while a cell has the caret, not the block the page's caret
    /// last stood in; a cell's text doesn't move when Edit turns on (the row buttons have a rail of their own left of
    /// the table); and the cells a paste wrote are marked, so it doesn't overwrite rows below without a word.
    @MainActor static func checkTableEditDetails() {
        let markdown = "# Prices\n\n| Name | Qty |\n|---|--:|\n| Potato | 4 |\n| Onion | 1 |\n\nAfter.\n"
        func fields(_ view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? fields($0) } }
        func placed(editing: Bool) -> (page: Page, table: TableBlockView?, x: CGFloat?) {
            let page = Page(markdown)
            page.controller.setEditing(editing)
            page.view.textContainerInset = NSSize(width: 16, height: 36)
            page.view.setFrameSize(NSSize(width: 800, height: 600))
            page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)
            if let bitmap = page.view.bitmapImageRepForCachingDisplay(in: page.view.bounds) { page.view.cacheDisplay(in: page.view.bounds, to: bitmap) }
            let table = page.view.subviews.compactMap { $0 as? TableBlockView }.first
            let cell = table.flatMap { fields($0).first { $0.tag == 1000 } }
            return (page, table, cell.map { $0.convert(NSPoint.zero, to: page.view).x })
        }
        let reading = placed(editing: false), editing = placed(editing: true)
        expect(reading.x != nil && reading.x == editing.x, "a cell's text stays where it was when Edit turns on",
               "\(String(describing: reading.x)) then \(String(describing: editing.x))")

        let page = editing.page
        page.view.setSelectedRange(NSRange(location: 2, length: 0))
        page.controller.selectionChanged()
        let before = page.controller.format.styleTitle
        fields(editing.table ?? NSView()).first { $0.tag == 1000 }?.onFocus?()
        let inCell = page.controller.format
        page.view.setSelectedRange(NSRange(location: 2, length: 0))
        page.controller.selectionChanged()
        expect(before == "Heading 1" && inCell.styleTitle == "Table" && inCell.inTable && page.controller.format.styleTitle == "Heading 1",
               "the style menu says Table while a cell has the caret, and the heading's style again after", "\(before), \(inCell.styleTitle), \(page.controller.format.styleTitle)")

        guard let table = editing.table, let start = fields(table).first(where: { $0.tag == 1000 }) else { return expect(false, "the table's cells") }
        start.onTablePaste?([["Leek", "2"], ["Kale", "3"], ["Corn", "5"]])
        let marked = fields(table).filter { field in
            field.attributedStringValue.length > 0 && field.attributedStringValue.attribute(.backgroundColor, at: 0, effectiveRange: nil) != nil
        }.map(\.stringValue).sorted()
        expect(marked == ["2", "3", "5", "Corn", "Kale", "Leek"].sorted() || marked == ["2", "3", "5", "Corn", "Kale"].sorted(),
               "the cells a paste wrote are marked", "\(marked)")
    }

    /// Focus moving in and out of an editable table's cells, through their real field editor (Sol, round 3): the table
    /// keeps the width it was offered plus its rail, through focus, typing and a new row (each added another 22-point
    /// rail); and Escape back to the page gives the style menu the page's block again, not "Table".
    @MainActor static func checkTableEditFocus() {
        func fields(_ view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? fields($0) } }
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }

        guard let table = auditTable("| Name | Qty |\n|---|--:|\n| Potato | 4 |", editable: true) else { return expect(false, "the table parses") }
        table.onChange = { _, _, _ in }
        table.layout(width: 300)
        window.contentView?.addSubview(table)
        func widths() -> String { "\(Int(table.bounds.width))/\(Int(table.scroll.frame.width))" }
        let laidOut = widths()
        let cell = fields(table).first { $0.tag == 1001 }
        if let cell { window.makeFirstResponder(cell) }
        finishQueuedWork()
        let focused = widths()
        (window.firstResponder as? TableFieldEditor)?.insertText("5", replacementRange: NSRange(location: 1, length: 0))
        finishQueuedWork()
        let typed = widths()
        table.insertRow(at: 1)
        finishQueuedWork()
        let added = widths()
        let held = "\(300 + Int(table.leadingRail))/\(300 + Int(table.leadingRail))"
        expect([laidOut, focused, typed, added] == [held, held, held, held], "a table keeps the width it was offered through focus, typing and a new row",
               "laid out \(laidOut), focused \(focused), typed \(typed), row added \(added)")

        let page = Page("# Prices\n\n| Name | Qty |\n|---|--:|\n| Potato | 4 |\n\nAfter.\n")
        page.view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = page.view
        page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)
        if let bitmap = page.view.bitmapImageRepForCachingDisplay(in: page.view.bounds) { page.view.cacheDisplay(in: page.view.bounds, to: bitmap) }
        window.makeFirstResponder(page.view)
        page.view.setSelectedRange(NSRange(location: 2, length: 0))
        page.controller.selectionChanged()
        let before = page.controller.format.styleTitle
        guard let live = page.view.subviews.compactMap({ $0 as? TableBlockView }).first, let first = fields(live).first(where: { $0.tag == 1000 }) else {
            return expect(false, "the page's table has a cell")
        }
        window.makeFirstResponder(first)
        let inCell = page.controller.format.styleTitle
        (window.firstResponder as? TableFieldEditor)?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        finishQueuedWork()
        expect(before == "Heading 1" && inCell == "Table" && window.firstResponder === page.view && page.controller.format.styleTitle == "Heading 1",
               "Escape from a cell gives the page its caret and the style menu its block's style again",
               "\(before), \(inCell), then \(page.controller.format.styleTitle) with \(String(describing: window.firstResponder)) first")
    }

    /// The widest run of a colour along any row of a diagram drawn into a bitmap, in pixels: an edge alone is a line two
    /// or three pixels wide, an arrowhead much wider.
    @MainActor static func widestRun(of source: String, color: NSColor, size: NSSize = NSSize(width: 300, height: 240), down: Bool = false) -> Int {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return 0 }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        MermaidArtist.draw(MermaidDiagram.parse(source), in: NSRect(origin: .zero, size: size), theme: .paper, scale: 1)
        NSGraphicsContext.restoreGraphicsState()
        let target = color.usingColorSpace(.deviceRGB) ?? color
        var widest = 0
        let (outer, inner) = down ? (bitmap.pixelsWide, bitmap.pixelsHigh) : (bitmap.pixelsHigh, bitmap.pixelsWide)
        for a in 0..<outer {
            var run = 0
            for b in 0..<inner {
                let c = (down ? bitmap.colorAt(x: a, y: b) : bitmap.colorAt(x: b, y: a))?.usingColorSpace(.deviceRGB)
                let near = c.map { abs($0.redComponent - target.redComponent) + abs($0.greenComponent - target.greenComponent) + abs($0.blueComponent - target.blueComponent) < 0.12 && $0.alphaComponent > 0.8 } ?? false
                run = near ? run + 1 : 0
                widest = max(widest, run)
            }
        }
        return widest
    }

    /// Diagram edges end in an arrowhead where Mermaid draws one (Fable F5, Astra F8): a flowchart's `-->` and a sequence
    /// diagram's `->>`; a plain `---` line doesn't.
    @MainActor static func checkDiagramArrowheads() {
        let accent = HBTheme.paper.accent
        let flow = widestRun(of: "flowchart TD\nA-->B", color: accent), plain = widestRun(of: "flowchart TD\nA---B", color: accent)
        let sequence = widestRun(of: "sequenceDiagram\nAlice->>Bob: Hello", color: accent, down: true)
        expect(flow >= 6 && sequence >= 6 && plain <= 3, "an arrow ends in an arrowhead, a plain line doesn't", "flow \(flow), sequence \(sequence), plain \(plain)")
    }

    /// The audit's flowchart (Fable F5, Astra F18): an LR chart with a cycle and `-- yes -->` labels. Every node is in the
    /// block, in the order the arrows go, as wide as its label; the labelled edges are edges; a TD chart with a cycle and
    /// a branch is as tall as its nodes.
    @MainActor static func checkFlowchartLaysOut() {
        let audit = "flowchart LR\n    A[Agent writes report] --> B{Changed?}\n    B -- yes --> C[Reload in Hashbrown]\n    B -- no --> D((Idle))\n    C --> E[Review diff]\n    E --> A"
        guard case .flow(let direction, let nodes, let edges) = MermaidDiagram.parse(audit).kind else { return expect(false, "the audit's flowchart parses") }
        let labelled = edges.filter { $0.label != nil }.map { "\($0.from)-\($0.label ?? "")-\($0.to)" }
        expect(nodes.map(\.id) == ["A", "B", "C", "D", "E"] && labelled == ["B-yes-C", "B-no-D"], "`B -- yes --> C` is an edge labelled yes",
               "\(nodes.map(\.id)), \(labelled)")
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        for (source, width) in [(audit, CGFloat(620)), ("flowchart TD\nA-->B\nB-->C\nB-->D\nC-->A\nD-->E", 620)] {
            let diagram = MermaidDiagram.parse(source)
            guard case .flow(let way, let nodes, let edges) = diagram.kind else { continue }
            let height = MermaidArtist.height(diagram, width: width, scale: 1)
            let rect = NSRect(x: 12, y: 12, width: width - 24, height: height - 24)
            let frames = MermaidArtist.flowFrames(direction: way, nodes: nodes, edges: edges, in: rect, scale: 1)
            let outside = nodes.filter { !(frames[$0.id].map { rect.insetBy(dx: -0.5, dy: -0.5).contains($0) } ?? false) }.map(\.id)
            expect(outside.isEmpty, "\(way): every node is inside the block", "outside \(outside) of \(rect): \(frames)")
            // Drawn smaller to fit, a label shrinks with its box.
            let narrow = nodes.filter { node in
                guard let frame = frames[node.id] else { return true }
                let fit = frame.height / 34
                return frame.width < (NSAttributedString(string: node.label, attributes: [.font: font]).size().width + 16) * min(fit, 1) - 0.5
            }.map(\.label)
            expect(narrow.isEmpty, "\(way): every node is as wide as its label", "\(narrow)")
        }
        guard case .flow(_, let auditNodes, let auditEdges) = MermaidDiagram.parse(audit).kind else { return }
        let frames = MermaidArtist.flowFrames(direction: direction, nodes: auditNodes, edges: auditEdges, in: NSRect(x: 0, y: 0, width: 2000, height: 400), scale: 1)
        let x = { (id: String) in frames[id]?.minX ?? -1 }
        expect(x("A") < x("B") && x("B") < x("C") && x("C") < x("E") && x("B") < x("D"), "the nodes follow the arrows, the cycle's way back aside",
               "A \(x("A")), B \(x("B")), C \(x("C")), D \(x("D")), E \(x("E"))")
    }

    /// The other diagram kinds (Fable F5, F38): one it can't draw shows all its source under a line saying so (a gantt
    /// was cut off after five lines, broken syntax an empty box); a sequence diagram shows a participant's alias; a pie
    /// has its title, and a colour of its own for each slice in every theme.
    @MainActor static func checkDiagramKinds() {
        let plan = "gantt\n    title Release plan\n    dateFormat  YYYY-MM-DD\n    section Polish\n    Toolbar      :a1, 2026-11-20, 3d\n    History      :after a1, 4d\n    Find         :after a1, 2d\n    Sidebar      :after a1, 1d"
        let gantt = plan + "\n    Publish :after missing, 1d"
        let broken = "flowchart TD\n    A --> \n    --> B[["
        let ganttHeight = MermaidArtist.height(MermaidDiagram.parse(gantt), width: 600, scale: 1)
        // What it draws, given all the room it wants: its lowest ink, plus the block's padding.
        var needed: CGFloat = .greatestFiniteMagnitude
        if let tall = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 576, pixelsHigh: 1000, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                       isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: tall)
            MermaidArtist.draw(MermaidDiagram.parse(gantt), in: NSRect(x: 0, y: 0, width: 576, height: 1000), theme: .paper, scale: 1)
            NSGraphicsContext.restoreGraphicsState()
            let inked = (0..<1000).filter { y in (0..<576).contains { (tall.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.3 } }
            needed = CGFloat((inked.last ?? 1000) + 1) + 24
        }
        let said = [gantt, broken].map { MermaidArtist.describe(MermaidDiagram.parse($0)) }
        func ink(_ source: String, theme: HBTheme = .paper, size: NSSize = NSSize(width: 560, height: 200)) -> [UInt32: Int] {
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return [:] }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            MermaidArtist.draw(MermaidDiagram.parse(source), in: NSRect(origin: .zero, size: size), theme: theme, scale: 1)
            NSGraphicsContext.restoreGraphicsState()
            // Colours by eight levels a channel, so antialiasing falls into small bins of its own.
            var bins: [UInt32: Int] = [:]
            for x in 0..<bitmap.pixelsWide {
                for y in 0..<bitmap.pixelsHigh {
                    guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), c.alphaComponent > 0.9 else { continue }
                    bins[UInt32(c.redComponent * 7.99) << 6 | UInt32(c.greenComponent * 7.99) << 3 | UInt32(c.blueComponent * 7.99), default: 0] += 1
                }
            }
            return bins
        }
        let brokenInk = ink(broken).values.reduce(0, +)
        for source in [plan, "stateDiagram-v2\n[*] --> Ready\nReady --> [*]",
                       "classDiagram\nReport *-- Reading", "sequenceDiagram\nopt Check\nNote over A,B: Ready\nA-)B: Send\nend"] {
            let diagram = MermaidDiagram.parse(source)
            let size = NSSize(width: 560, height: MermaidArtist.height(diagram, width: 584, scale: 1) - 24)
            expect(diagram.kind.drawable && ink(source, size: size).values.reduce(0, +) > 200,
                   "draw a native " + String(source.prefix { !$0.isNewline }))
        }
        expect(ganttHeight >= needed && said.allSatisfy { $0.hasPrefix("Can't draw this diagram") } && brokenInk > 200,
               "a diagram it can't draw shows all its source, saying so", "gantt \(ganttHeight) of \(needed); \(said); broken syntax drew \(brokenInk) points")

        let sequence = "sequenceDiagram\n    participant U as Owner\n    participant A as Agent\n    U->>A: Audit the app\n    A-->>U: report.md"
        let told = MermaidArtist.describe(MermaidDiagram.parse(sequence))
        expect(told.contains("Owner to Agent: Audit the app") && told.contains("Agent to Owner: report.md"), "a participant shows its alias", told)

        let pie = "pie title Findings by category\n    \"Visual\" : 12\n    \"Broken\" : 7\n    \"Missing\" : 9"
        expect(MermaidArtist.describe(MermaidDiagram.parse(pie)).hasPrefix("Findings by category"), "a pie has its title", MermaidArtist.describe(MermaidDiagram.parse(pie)))
        let eight = "pie\n" + (1...8).map { "\"Slice \($0)\" : 1" }.joined(separator: "\n")
        let short = HBTheme.all.compactMap { theme -> String? in
            // Each slice a big patch of its own colour (the bitmap's background is clear, so it isn't counted).
            let big = ink(eight, theme: theme, size: NSSize(width: 560, height: 260)).values.filter { $0 > 400 }.count
            return big >= 8 ? nil : "\(theme.id) \(theme.isDark ? "dark" : "light"): \(big)"
        }
        expect(short.isEmpty, "every slice of a pie has its own colour, in every theme", "\(short)")
    }

    /// A flowchart's arrowhead sits at its destination, outside it, in each of the four directions (Sol, round 4a: for
    /// BT and RL every pixel the head added was inside B, whose rank was placed as for TD and LR).
    @MainActor static func checkArrowheadsAtTheDestination() {
        let size = NSSize(width: 300, height: 240)
        let accent = HBTheme.paper.accent.usingColorSpace(.deviceRGB) ?? HBTheme.paper.accent
        /// The points drawn in the accent colour, in the drawing's own coordinates (y up).
        func accentPoints(_ source: String) -> Set<[Int]> {
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                                                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return [] }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            MermaidArtist.draw(MermaidDiagram.parse(source), in: NSRect(origin: .zero, size: size), theme: .paper, scale: 1)
            NSGraphicsContext.restoreGraphicsState()
            var points: Set<[Int]> = []
            for x in 0..<bitmap.pixelsWide {
                for y in 0..<bitmap.pixelsHigh {
                    guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), c.alphaComponent > 0.8,
                          abs(c.redComponent - accent.redComponent) + abs(c.greenComponent - accent.greenComponent) + abs(c.blueComponent - accent.blueComponent) < 0.12 else { continue }
                    points.insert([x, bitmap.pixelsHigh - 1 - y])
                }
            }
            return points
        }
        func distance(_ point: [Int], _ rect: NSRect) -> CGFloat {
            let (x, y) = (CGFloat(point[0]) + 0.5, CGFloat(point[1]) + 0.5)
            return hypot(max(rect.minX - x, 0, x - rect.maxX), max(rect.minY - y, 0, y - rect.maxY))
        }
        for direction in ["TD", "BT", "LR", "RL"] {
            let head = accentPoints("flowchart \(direction)\nA-->B").subtracting(accentPoints("flowchart \(direction)\nA---B"))
            guard case .flow(let way, let nodes, let edges) = MermaidDiagram.parse("flowchart \(direction)\nA-->B").kind,
                  case let frames = MermaidArtist.flowFrames(direction: way, nodes: nodes, edges: edges, in: NSRect(origin: .zero, size: size), scale: 1),
                  let a = frames["A"], let b = frames["B"] else { expect(false, "\(direction): the flowchart lays out A and B"); continue }
            let inside = head.filter { distance($0, b.insetBy(dx: 1, dy: 1)) == 0 }.count
            let atB = head.filter { distance($0, b) <= 12 && distance($0, b) < distance($0, a) }.count
            expect(head.count >= 6 && inside == 0 && atB == head.count, "\(direction): an arrowhead ends at its destination's edge, outside it",
                   "\(head.count) head pixels, \(inside) inside B, \(atB) at B's edge; A \(a), B \(b)")
        }
    }

    /// A diagram's and an HTML block's source editors (Astra F25): ⌘↩ applies the edit, as their Apply button says, and
    /// the diagram is drawn from what's typed as it's typed.
    @MainActor static func checkSourceEditorsApply() {
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 500, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        func commandReturn() -> NSEvent? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber, context: nil,
                             characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
        }
        var applied: String?
        let diagram = MermaidBlockView(blockID: UUID(), source: "flowchart TD\nA-->B", theme: .paper, zoom: 1, editable: true)
        diagram.canEdit = { true }
        diagram.onApply = { applied = $0 }
        diagram.layout(width: 400)
        window.contentView?.addSubview(diagram)
        let before = diagram.fittingHeight
        _ = diagram.openEditor()
        let editor = diagram.subviews.compactMap { $0 as? NSTextView }.first
        editor?.string = "flowchart TD\nA-->B\nB-->C"
        editor.map { diagram.textDidChange(Notification(name: NSText.didChangeNotification, object: $0)) }
        diagram.layout(width: 400)
        let grown = diagram.fittingHeight - MermaidBlockView.editorArea
        if let editor { window.makeFirstResponder(editor) }
        let taken = commandReturn().map { window.firstResponder?.performKeyEquivalent(with: $0) ?? false } ?? false
        expect(grown > before && taken && applied == "flowchart TD\nA-->B\nB-->C", "a diagram is drawn from what's typed, and ⌘↩ applies it",
               "height \(before) then \(grown), key taken \(taken), applied \(String(describing: applied))")
    }

    /// While a diagram's source is open, Find and VoiceOver speak of the diagram drawn from what's typed, as the page
    /// shows it (Sol, round 4a: "ThirdNode" typed was drawn, but Find found none and the label said "A to B").
    @MainActor static func checkDiagramFollowsTyping() {
        let page = Page("```mermaid\nflowchart TD\nA-->B\n```\n")
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        window.contentView = page.view
        page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)
        if let bitmap = page.view.bitmapImageRepForCachingDisplay(in: page.view.bounds) { page.view.cacheDisplay(in: page.view.bounds, to: bitmap) }
        guard let diagram = page.view.subviews.compactMap({ $0 as? MermaidBlockView }).first, diagram.openEditor(),
              let editor = diagram.subviews.compactMap({ $0 as? NSTextView }).first else { return expect(false, "the page's diagram opens its source") }
        page.controller.query = "ThirdNode"
        page.controller.refreshFind()
        let before = page.controller.findCount
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.insertText("\nB-->C[ThirdNode]", replacementRange: editor.selectedRange())
        finishQueuedWork()
        let label = diagram.accessibilityLabel() ?? ""
        let menu = Palette(page: page.controller, workspace: .constant(Workspace()), start: .font(\.text))
        menu.query = "Palatino"
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        menu.back()
        expect(page.controller.widgets.liveViews.contains { $0 === diagram } && !editor.isHidden, "trying a font leaves an open diagram editor in place")
        page.controller.updatePageOptions { $0.imageWidths["sample"] = 120 }
        expect(page.controller.widgets.liveViews.contains { $0 === diagram } && !editor.isHidden, "image sizing preserves the diagram draft")
        expect(before == 0 && page.controller.findCount == 1 && diagram.find("ThirdNode") == 1 && label.contains("B to ThirdNode"),
               "Find and the diagram's description follow what's typed in its source", "found \(before) then \(page.controller.findCount); \"\(label)\"")
        page.controller.query = ""
    }

    /// A `<details>` opened by hand stays open when the page is drawn again, as Edit, zoom and a theme change do (Astra:
    /// it closed itself).
    /// The JSON bar fits a narrow window (Fable F9, Astra F22): its four text buttons wanted about 700 points, and
    /// "Previous" broke mid-word. Arrows are icons with their names kept, and the copy actions fold into one menu.
    @MainActor static func checkJSONBarFits() {
        let page = Page("")
        page.controller.load(text: "{\"name\": \"Hashbrown\", \"tags\": [\"md\", \"json\"]}\n", filename: "bar.json", url: nil)
        let hosting = NSHostingView(rootView: JSONBar(page: page.controller))
        expect(hosting.fittingSize.width <= 420, "the JSON bar fits a narrow window", "\(hosting.fittingSize.width) points wide")
    }

    /// JSON folds and has line numbers (Fable F9: 9,000 fields, neither): folding an array takes its lines off the page
    /// and leaves the text alone, a later line keeps its number in the file, the text sits right of a gutter for the
    /// numbers, and Find unfolds what it finds.
    @MainActor static func checkJSONFolds() {
        let items = (1...40).map { "    \"item-\($0)\"" }.joined(separator: ",\n")
        let text = "{\n  \"name\": \"x\",\n  \"tags\": [\n\(items)\n  ],\n  \"after\": true\n}\n"
        let page = Page("")
        page.controller.load(text: text, filename: "folds.json", url: nil)
        page.view.setFrameSize(NSSize(width: 800, height: 600))
        func height() -> CGFloat {
            page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)
            return page.view.layoutManager?.usedRect(for: page.view.textContainer!).height ?? 0
        }
        let open = height()
        // Folding the array takes off its 40 items and its closing line, and leaves no blank line.
        let line = page.view.layoutManager?.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).height ?? 1
        page.controller.toggleFold(line: 2)
        let folded = height()
        let after = (text as NSString).range(of: "\"after\"").location
        expect(page.controller.jsonFolds.count == 2 && abs((open - folded) / line - 41) < 0.5 && page.view.string == text,
               "folding an array takes its lines off the page and leaves the text alone", "\(page.controller.jsonFolds.count) folds; \(open) then \(folded) tall, \((open - folded) / line) lines")
        expect(page.controller.lineNumber(at: after) == 45 && page.view.numberGutter > 20 && page.view.textContainerOrigin.x >= page.view.numberGutter,
               "a later line keeps its number, and the text sits right of the numbers", "line \(page.controller.lineNumber(at: after)), text at \(page.view.textContainerOrigin.x)")
        page.controller.query = "item-20"
        page.controller.refreshFind()
        expect(page.controller.foldedLines.isEmpty && height() > folded, "Find unfolds what it finds", "\(page.controller.foldedLines)")
        page.controller.query = ""
    }

    /// Every kind of document window tabs by the same rule (Fable F34: Markdown files opened as windows, JSON and HTML
    /// as tabs of one window): each takes the same tabbing identifier, so they group by the Mac's tab setting alone.
    @MainActor static func checkWindowsTabAlike() {
        var identifiers: [String] = []
        for (name, text) in [("tabs.md", "# Tabs\n"), ("tabs.json", "{\"a\": 1}\n"), ("tabs.html", "<p>Hi</p>\n")] {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            let hosting = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: text)), fileURL: file))
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 400), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            finishQueuedWork()
            identifiers.append(window.tabbingIdentifier)
            window.contentView = nil
            window.close()
        }
        expect(Set(identifiers) == [DocumentTabbing.identifier], "Markdown, JSON and HTML windows tab alike", "\(identifiers)")
    }

    /// What's opened with Hashbrown goes where it belongs (Fable F13: a folder did nothing): a folder to a window's
    /// sidebar, a file or a package (a bundle that looks like one file) to the documents.
    @MainActor static func checkOpenedURLsRoute() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hb-route-\(UUID().uuidString)")
        let package = folder.appendingPathComponent("Notes.rtfd")
        try? FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.md")
        try? "# A\n".write(to: file, atomically: true, encoding: .utf8)
        let route = AppDelegate.route([folder, file, package])
        expect(route.folders == [folder] && route.files == [file, package], "a folder goes to the sidebar, a file and a package to the documents",
               "\(route.folders.map(\.lastPathComponent)) / \(route.files.map(\.lastPathComponent))")
    }

    /// A `.jsonl` or `.ndjson` file is one the document opens (Fable F17: it opened nothing).
    @MainActor static func checkJSONLinesReadable() {
        let readable = HashbrownDocument.readableContentTypes.compactMap(\.preferredFilenameExtension)
        expect(readable.contains("jsonl") && readable.contains("ndjson"), "JSON Lines files open", "\(readable)")
    }

    /// Broken JSON says where it breaks, and Show puts the caret there (Fable F9: raw text and "0 fields", no error).
    @MainActor static func checkBrokenJSONSaysWhere() {
        let text = #"{"name": "hashbrown", "tags": ["md", "json",], oops}"# + "\n"
        let page = Page("")
        page.controller.load(text: text, filename: "broken.json", url: nil)
        let problem = page.controller.jsonProblem
        page.controller.revealJSONProblem()
        expect(problem?.line == 1 && problem?.column == 48 && page.view.selectedRange().location == (text as NSString).range(of: "oops").location,
               "broken JSON says where it breaks, and Show goes there", "\(String(describing: problem)), caret at \(page.view.selectedRange().location)")
        let fine = Page("")
        fine.controller.load(text: "{\"ok\": true}\n", filename: "fine.json", url: nil)
        expect(fine.controller.jsonProblem == nil, "and JSON that parses has no problem")
    }

    @MainActor static func checkInlineMathIsRead() {
        // Inline math to VoiceOver (Astra F17): the formula as written, at its place on the page; it was a blank
        // attachment. A display formula is its own block (MathBlockView) and isn't listed twice.
        let page = Page("Energy is $E = mc^2$ here.\n\n$$\n\\int_0^1 x\\,dx\n$$\n")
        page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)
        let math = (page.view.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }.filter { $0.accessibilityLabel() == "Math" }
        expect(math.count == 1 && math.first?.accessibilityValue() as? String == "E = mc^2" && math.first?.accessibilityRole() == .staticText,
               "inline math reads as its formula", "\(math.map { "\(String(describing: $0.accessibilityRole())) \(String(describing: $0.accessibilityValue()))" })")
    }

    @MainActor static func checkDetailsStayOpen() {
        let id = UUID()
        func block() -> HTMLBlockView {
            HTMLBlockView(blockID: id, source: "<details><summary>More</summary><p>Folded words.</p></details>", baseURL: nil, theme: .paper, zoom: 1,
                          onResize: {}, openLink: { _ in false })
        }
        func buttons(_ view: NSView) -> [NSButton] { view.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? buttons($0) } }
        let first = block()
        let toggle = buttons(first).first { $0.accessibilityValue() as? String == "collapsed" }
        toggle?.performClick(nil)
        let opened = toggle?.accessibilityValue() as? String
        let again = block()
        let state = buttons(again).first { ["collapsed", "expanded"].contains($0.accessibilityValue() as? String ?? "") }?.accessibilityValue() as? String
        expect(opened == "expanded" && state == "expanded", "a details opened by hand is still open when its block is drawn again", "\(String(describing: opened)) then \(String(describing: state))")

        // Sol, round 4a: the source opened and cancelled, unchanged, in the same block view. One opened by hand and one
        // open in the file closed by hand stay as they were left (the first closed, the second opened again).
        let two = HTMLBlockView(blockID: UUID(), source: "<details><summary>One</summary><p>First.</p></details>\n<details open><summary>Two</summary><p>Second.</p></details>",
                                baseURL: nil, theme: .paper, zoom: 1, editable: true, onResize: {}, openLink: { _ in false })
        two.canEdit = { true }
        two.layout(width: 400)
        func states() -> [String] { buttons(two).compactMap { $0.accessibilityValue() as? String }.filter { ["collapsed", "expanded"].contains($0) } }
        buttons(two).filter { ["collapsed", "expanded"].contains($0.accessibilityValue() as? String ?? "") }.forEach { $0.performClick(nil) }
        let left = states()
        let opening = two.openEditor()
        let whileOpen = states()
        two.cancel()
        expect(opening && left == ["expanded", "collapsed"] && whileOpen == ["expanded", "expanded"] && states() == left,
               "and as they were left after its source is opened and cancelled unchanged", "left \(left), editing \(whileOpen), after Cancel \(states())")
    }

    /// Everything a view puts in the accessibility tree, by role and name, as an assistive app walks it.
    static func accessibilityTree(_ element: Any, depth: Int = 0) -> [(role: String, label: String)] {
        guard depth < 10, let object = element as? NSObject else { return [] }
        // Through the methods, not key-value coding: a button cell's proxy has no keys and throws.
        let any = object as AnyObject
        let role = (any.accessibilityRole?() ?? nil)?.rawValue ?? ""
        let label = (any.accessibilityLabel?() ?? nil) ?? ""
        let children = (any.accessibilityChildren?() ?? nil) ?? []
        return [(role, label)] + children.flatMap { accessibilityTree($0, depth: depth + 1) }
    }

    /// A table's buttons to an assistive app (Astra F7, Fable F15): in Read none, since nothing can be edited; in Edit
    /// each action once, by its own name ("Row 1 actions", not "Row actions" for every row).
    @MainActor static func checkTableActionsListedOnce() {
        for editable in [false, true] {
            guard let table = auditTable("| Name | Qty |\n|---|--:|\n| Potato | 4 |\n| Onion | 1 |", editable: editable) else { continue }
            table.layout(width: 300)
            let buttons = accessibilityTree(table).filter { $0.role == NSAccessibility.Role.button.rawValue }.map(\.label)
            if editable {
                let expected: Set = ["Append table row", "Append table column", "Header row actions", "Row 1 actions", "Row 2 actions", "Column 1 actions", "Column 2 actions"]
                expect(buttons.count == expected.count && Set(buttons) == expected, "in Edit, each table action is listed once, by its own name", "\(buttons)")
            } else {
                expect(buttons.isEmpty, "in Read, a table lists no editing buttons", "\(buttons)")
            }
        }
    }

    /// A table's cells take accessibility focus in Read as in Edit, and its description counts the rows it has now
    /// (Fable F15: it still said "2 rows" after one was added).
    @MainActor static func checkTableCellsFocusAndCount() {
        func fields(_ view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? fields($0) } }
        guard let reading = auditTable("| Name | Qty |\n|---|--:|\n| Potato | 4 |"), let editing = auditTable("| Name | Qty |\n|---|--:|\n| Potato | 4 |", editable: true) else { return }
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        reading.layout(width: 300)
        window.contentView?.addSubview(reading)
        let cell = fields(reading).first { $0.tag == 1000 }
        cell?.setAccessibilityFocused(true)
        let focused = window.firstResponder === cell || (window.firstResponder as? NSTextView)?.delegate === cell
        expect(cell != nil && focused, "a table cell in Read takes accessibility focus", String(describing: window.firstResponder))

        editing.layout(width: 300)
        editing.onChange = { _, _, _ in }
        let before = editing.accessibilityLabel()
        func buttons(_ view: NSView) -> [TableActionButton] { view.subviews.flatMap { ($0 as? TableActionButton).map { [$0] } ?? buttons($0) } }
        let append = buttons(editing).first { $0.accessibilityLabel() == "Append table row" }
        _ = append?.accessibilityPerformPress()
        expect(before == "Table, 2 columns, 1 row" && editing.accessibilityLabel() == "Table, 2 columns, 2 rows",
               "a table's description counts its rows, after one is added too", "\(String(describing: before)) then \(String(describing: editing.accessibilityLabel()))")
    }

    /// Tables wider than the prose column, on a page drawn a part at a time, as a scrolled window draws it.
    static func checkWideTables() {
        func table(_ name: String) -> String {
            let words = "a fairly long cell of words that makes this table wider than the prose column"
            let rows = (0..<24).map { "| \(name)-\($0) | \(words) | Swift | example/\(name)-\($0) | \(words) |" }
            return (["| \(name) | What | Language | Remote | Notes |", "|---|---|---|---|---|"] + rows).joined(separator: "\n")
        }
        let page = Page("# Wide tables\n\nIntro.\n\n\(table("first"))\n\nBetween.\n\n\(table("second"))\n\nMore.\n\n\(table("third"))\n\nEnd.\n")
        page.controller.setEditing(false)
        page.controller.zoomReset()
        let view = page.view
        func settle() {
            view.layoutManager?.ensureLayout(for: view.textContainer!)
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        func draw(_ rect: NSRect) {
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: rect) else { return }
            view.cacheDisplay(in: rect, to: bitmap)
        }
        func tables() -> [NSRect] { view.subviews.filter { $0 is TableBlockView }.map(\.frame).sorted { $0.minY < $1.minY } }
        func apart(_ frames: [NSRect]) -> Bool { zip(frames, frames.dropFirst()).allSatisfy { !$0.intersects($1) } }

        // A narrow page first: the tables wrap and stand tall. All three are drawn, so each is on the page.
        view.setFrameSize(NSSize(width: 760, height: 40000))
        settle()
        draw(view.bounds)
        let narrow = tables()
        expect(narrow.count == 3 && apart(narrow), "three tables are drawn one under the other", "\(narrow)")

        // The window widens: the tables break out of the column, get shorter, and everything under them moves up.
        // Only the part of the page in view is drawn again, here the part the third table moved into.
        view.setFrameSize(NSSize(width: 1400, height: 40000))
        settle()
        let third = (view.string as NSString).range(of: "\u{FFFC}", options: .backwards)
        let glyph = view.layoutManager!.glyphIndexForCharacter(at: third.location)
        draw(view.layoutManager!.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y))
        let wide = tables()
        expect(wide.count == 3 && apart(wide), "after the page widens, a table out of view isn't left over the one that moved into view", "\(wide)")
        expect(wide.allSatisfy { $0.width > 1000 }, "and each takes the wide page", "\(wide)")

        // A changed table's bar sits in the margin beside the table, not under its cells.
        let order = page.controller.shown.order
        let changed = order.first { view.textStorage?.attribute(.attachment, at: $0.range.location, effectiveRange: nil) != nil }
        let bar = changed.map { view.changeBar(for: $0.range) } ?? .zero
        expect(bar.height > 0 && !wide.contains { $0.intersects(bar) } && bar.minX >= 0, "a wide table's change bar is beside the table, not across it", "bar \(bar), tables \(wide)")
        let prose = order.first.map { view.changeBar(for: $0.range) } ?? .zero
        expect(prose.maxX <= view.textContainerOrigin.x && prose.minX >= view.textContainerOrigin.x - 20, "and a paragraph's is just left of the column", "\(prose) \(view.textContainerOrigin)")

        // The owner's 3-column, very wide screenshot: a no-space source made the table cross a pink
        // change marker. At the same broad page geometry it now wraps in a bounded cell.
        let token = String(repeating: "source_path_", count: 30)
        let screenshot = Page("| Fact | First-hand? | Source |\n|---|---|---|\n| Shortfall | Yes | \(token) |\n")
        screenshot.controller.setEditing(false)
        screenshot.controller.zoom = 0.83
        screenshot.view.setFrameSize(NSSize(width: 3420, height: 1200))
        screenshot.view.layoutManager?.ensureLayout(for: screenshot.view.textContainer!)
        if let bitmap = screenshot.view.bitmapImageRepForCachingDisplay(in: screenshot.view.bounds) { screenshot.view.cacheDisplay(in: screenshot.view.bounds, to: bitmap) }
        let frame = screenshot.view.subviews.compactMap { $0 as? TableBlockView }.first?.frame ?? .zero
        let tableBlock = screenshot.controller.shown.order.first { screenshot.view.textStorage?.attribute(.attachment, at: $0.range.location, effectiveRange: nil) != nil }
        let marker = tableBlock.map { screenshot.view.changeBar(for: $0.range) } ?? .zero
        expect(frame.width <= 1100 && frame.width > 0 && marker.height > 0 && !frame.intersects(marker),
               "the screenshot's long-token table stays bounded and its change marker stays outside", "table \(frame), marker \(marker)")

        // A wide table inside a quote. The quote is one block and the table isn't its first piece, so both of
        // the quote's bars have to look past where the block starts.
        let quoted = Page("Intro.\n\n> Some introduction.\n>\n> \(table("quoted").replacingOccurrences(of: "\n", with: "\n> "))\n\nEnd.\n")
        quoted.controller.setEditing(false)
        quoted.controller.zoomReset()
        quoted.view.setFrameSize(NSSize(width: 1400, height: 8000))
        quoted.view.layoutManager?.ensureLayout(for: quoted.view.textContainer!)
        if let bitmap = quoted.view.bitmapImageRepForCachingDisplay(in: quoted.view.bounds) { quoted.view.cacheDisplay(in: quoted.view.bounds, to: bitmap) }
        let inQuote = quoted.view.subviews.first { $0 is TableBlockView }?.frame ?? .zero
        let column = quoted.view.textContainerOrigin.x
        let quote = quoted.controller.shown.order.first { entry in
            (quoted.view.string as NSString).substring(with: entry.range).contains("\u{FFFC}")
        }
        let quoteChange = quote.map { quoted.view.changeBar(for: $0.range) } ?? .zero
        let quoteBars = quote.map { quoted.view.quoteBars(in: $0.range) } ?? []
        expect(inQuote.width > 1000 && inQuote.minX < column && quote.map { $0.range.length > 2 } == true, "a wide table in a quote breaks out of the column", "table \(inQuote), column at \(column), quote \(String(describing: quote?.range))")
        expect(quoteChange.height > inQuote.height && !quoteChange.intersects(inQuote), "a quote's change bar is beside its wide table, not across it", "bar \(quoteChange), table \(inQuote)")
        expect(!quoteBars.isEmpty && !quoteBars.contains { $0.intersects(inQuote) }, "and so is the quote's own bar", "bars \(quoteBars), table \(inQuote)")
        expect(quoteBars.contains { $0.minX == column } && !quoteBars.contains { $0.intersects(quoteChange) }, "which stays at the column beside the quote's text, clear of the change bar", "bars \(quoteBars), change bar \(quoteChange), column at \(column)")

        // Every kind of widget: the frame worked out from the layout is the frame drawing gives it.
        let kinds = Page("Intro.\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n> [!NOTE] Title\n> Body.\n\n---\n\n$$\nx^2\n$$\n\n```mermaid\nflowchart TD\nA-->B\n```\n\n\(table("wide"))\n")
        kinds.controller.zoomReset()
        kinds.view.setFrameSize(NSSize(width: 1400, height: 8000))
        kinds.view.layoutManager?.ensureLayout(for: kinds.view.textContainer!)
        if let bitmap = kinds.view.bitmapImageRepForCachingDisplay(in: kinds.view.bounds) { kinds.view.cacheDisplay(in: kinds.view.bounds, to: bitmap) }
        var drawn: [String] = []
        var worked: [String] = []
        let storage = kinds.view.textStorage!
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let hosted = ((value as? NSTextAttachment)?.attachmentCell as? ViewCell)?.hosted, hosted.superview === kinds.view else { return }
            drawn.append("\(type(of: hosted)) \(hosted.frame)")
            worked.append("\(type(of: hosted)) \(kinds.view.widgetFrame(at: range.location) ?? .zero)")
        }
        expect(drawn.count == 6 && drawn == worked, "a widget's place worked out from the layout is where drawing puts it", "drawn  \(drawn)\nlayout \(worked)")

        // Placing them runs after every keystroke's layout, so it mustn't measure the tables again.
        let para = String(repeating: "Some words in a paragraph with **bold** and `code` and a [link](https://example.com). ", count: 4)
        let big = (0..<400).map { "## Section \($0)\n\n\(para)\n\n- one\n- two\n\n" + ($0 % 10 == 0 ? table("t\($0)") + "\n\n" : "") }.joined()
        let large = Page(big)
        large.controller.zoomReset()
        large.view.setFrameSize(NSSize(width: 1400, height: 400000))
        large.view.layoutManager?.ensureLayout(for: large.view.textContainer!)
        let band = NSRect(x: 0, y: 0, width: 1400, height: 12000)
        if let bitmap = large.view.bitmapImageRepForCachingDisplay(in: band) { large.view.cacheDisplay(in: band, to: bitmap) }
        let start = Date()
        for _ in 0..<50 { large.view.placeWidgets() }
        let each = Date().timeIntervalSince(start) / 50 * 1000
        expect(each < 3, "placing a 340 KB page's widgets takes well under a keystroke", "\(each) ms a call")

        // The page asks a table how wide it wants to be on every layout and every draw. Working that out
        // measures every cell and every word, so the answer is kept until a cell changes.
        if let asked = large.view.subviews.compactMap({ $0 as? TableBlockView }).first {
            let start = Date()
            for _ in 0..<200 { _ = asked.preferredWidth(column: 700, limit: 1304) }
            let all = Date().timeIntervalSince(start) * 1000
            expect(all < 10, "asking a table its width two hundred times measures its cells once", "\(all) ms")
        }
        let short = { (texts: [String]) in texts.map { MDCell(inlines: [.text($0)]) } }
        let edited = TableBlockView(blockID: UUID(), align: [.left, .left], header: short(["a", "b"]), rows: [short(["1", "2"])], theme: .paper, zoom: 1, editable: true)
        let before = edited.preferredWidth(column: 100, limit: 5000)
        func fields(in view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? fields(in: $0) } }
        if let cell = fields(in: edited).first(where: { $0.tag == 1000 }) {
            cell.isEditable = true
            cell.stringValue = "a cell that has grown a good deal wider than it was before the edit"
            edited.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: cell))
            finishQueuedWork()
        }
        expect(edited.preferredWidth(column: 100, limit: 5000) > before + 200, "and an edited cell is measured again", "\(before) then \(edited.preferredWidth(column: 100, limit: 5000))")
    }

    /// HTML tags inside a sentence of Markdown: each is in the page's text exactly as written and saved from
    /// there, left out of the layout unless the caret is at its element, and drawn as what it does.
    static func checkInlineHTML() {
        func edited(_ markdown: String, after needle: String, _ expected: String, _ label: String) {
            let page = Page(markdown)
            page.type("X", after: needle)
            expectSaved(page, expected, label)
        }
        func index(_ page: Page, _ needle: String) -> Int { (page.view.string as NSString).range(of: needle).location }
        /// How much room the characters of `needle` take on their line.
        func width(_ page: Page, _ needle: String) -> CGFloat {
            guard let layout = page.view.layoutManager, let container = page.view.textContainer else { return -1 }
            let range = (page.view.string as NSString).range(of: needle)
            guard range.location != NSNotFound else { return -1 }
            layout.ensureLayout(for: container)
            // From the end of the character before it to the start of the one after (asking for the rectangle
            // of characters that aren't laid out answers with their neighbour's).
            let next = layout.glyphIndexForCharacter(at: NSMaxRange(range))
            let end = layout.lineFragmentRect(forGlyphAt: next, effectiveRange: nil).minX + layout.location(forGlyphAt: next).x
            guard range.location > 0 else { return end - container.lineFragmentPadding }
            let previous = layout.glyphRange(forCharacterRange: NSRange(location: range.location - 1, length: 1), actualCharacterRange: nil)
            return end - layout.boundingRect(forGlyphRange: previous, in: container).maxX
        }
        func line(_ page: Page, _ needle: String) -> CGFloat {
            guard let layout = page.view.layoutManager, let container = page.view.textContainer else { return -1 }
            layout.ensureLayout(for: container)
            return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index(page, needle)), effectiveRange: nil).minY
        }
        func caret(_ page: Page, _ needle: String, offset: Int = 0) { page.view.setSelectedRange(NSRange(location: index(page, needle) + offset, length: 0)) }
        func traits(_ page: Page, _ needle: String) -> NSFontTraitMask {
            (page.view.textStorage?.attribute(.font, at: index(page, needle), effectiveRange: nil) as? NSFont).map { NSFontManager.shared.traits(of: $0) } ?? []
        }

        // Saved byte for byte, whatever is in the tags: characters Markdown would escape, odd spacing, capitals.
        let keys = "Press <kbd>⌘</kbd> + <KBD  class='k'>K</KBD> to see <a href=\"my_notes.md\" title=\"[draft] 2*3\">the *notes*</a>, then<br/>wait <!-- a * note --> here.\n\nBody.\n"
        edited(keys, after: "Body", keys.replacingOccurrences(of: "Body", with: "BodyX"), "typing elsewhere leaves a sentence's HTML tags as written")
        edited(keys, after: "wait", keys.replacingOccurrences(of: "wait", with: "waitX"), "typing in the sentence keeps every tag in it as written")
        edited(keys, after: "the ", keys.replacingOccurrences(of: "the *", with: "the X*"), "typing inside an HTML link keeps the link's tags, and the Markdown inside them")
        for (label, text) in [("a list item", "- one <kbd>K</kbd> now\n- two\n"), ("a heading", "## Press <kbd>K</kbd> now\n\nBody.\n"),
                              ("a quote", "> Press <kbd>K</kbd> now\n\nBody.\n"), ("bold Markdown", "**<kbd>K</kbd> now** and more\n"),
                              ("sub and superscript", "H<sub>2</sub>O and x<sup>2</sup> now\n")] {
            edited(text, after: "now", text.replacingOccurrences(of: "now", with: "nowX"), "tags in \(label) survive an edit beside them")
        }
        edited("Press <kbd>K</kbd> now\n", after: "K", "Press <kbd>KX</kbd> now\n", "typing at the end of an element's text stays inside the element")
        edited("Press <kbd>K</kbd> now\n", after: "</kbd>", "Press <kbd>K</kbd>X now\n", "typing after a closing tag goes after it")
        edited("Press <kbd>K</kbd> now\n", after: "Press ", "Press X<kbd>K</kbd> now\n", "typing before an opening tag goes before it")

        // Left out of the layout, and drawn as what they do.
        let page = Page("Press <kbd>K</kbd> or <b>wet</b> <i>slanted</i> <s>gone</s> H<sub>2</sub>O then<br>next line, <a href=\"docs/x.md\">go</a>.\n\nBody text.\n")
        caret(page, "Body")
        let storage = page.view.textStorage!
        expect(width(page, "<kbd>") < 1 && width(page, "</kbd>") < 1 && width(page, "<br>") < 1 && width(page, "<a href=\"docs/x.md\">") < 1, "a sentence's tags take no room on the page",
               "\(width(page, "<kbd>")), \(width(page, "</kbd>")), \(width(page, "<br>")), \(width(page, "<a href=\"docs/x.md\">"))")
        expect(width(page, "Press ") > 20 && width(page, "wet") > 10, "and the words around them do")
        expect(traits(page, "wet").contains(.boldFontMask) && traits(page, "slanted").contains(.italicFontMask) && !traits(page, "Press").contains(.boldFontMask), "<b> is bold and <i> is italic")
        expect(storage.attribute(.strikethroughStyle, at: index(page, "gone"), effectiveRange: nil) != nil, "<s> is struck through")
        expect(storage.attribute(.backgroundColor, at: index(page, "K</kbd>"), effectiveRange: nil) != nil, "<kbd> has a key's background")
        expect((storage.attribute(.baselineOffset, at: index(page, "2</sub>"), effectiveRange: nil) as? CGFloat ?? 0) < 0, "<sub> sits below the line")
        expect(storage.attribute(.link, at: index(page, "go</a>"), effectiveRange: nil) as? String == "docs/x.md", "<a href> is a link that can be pressed")
        expect(line(page, "next line") > line(page, "then"), "<br> breaks the line", "\(line(page, "then")) then \(line(page, "next line"))")
        // What they do isn't Markdown's: an edit beside them writes no ** or ~~ or [ ]( ).
        page.type("X", after: "next line")
        expectSaved(page, "Press <kbd>K</kbd> or <b>wet</b> <i>slanted</i> <s>gone</s> H<sub>2</sub>O then<br>next lineX, <a href=\"docs/x.md\">go</a>.\n\nBody text.\n",
                    "what a tag does to its text is saved as the tag, not as Markdown")

        // With the caret at an element, its tags show as typed; when it leaves, they go again.
        caret(page, "Body")
        let hidden = width(page, "<b>")
        caret(page, "wet", offset: 1)
        let shown = (width(page, "<b>"), width(page, "</b>"), width(page, "<kbd>"))
        caret(page, "Body")
        expect(hidden < 1 && shown.0 > 10 && shown.1 > 10 && shown.2 < 1 && width(page, "<b>") < 1, "the caret in an element shows that element's tags, and only then",
               "\(hidden), \(shown), \(width(page, "<b>"))")
        caret(page, "<b>")
        expect(width(page, "<b>") > 10, "the caret just before an element shows them too")
        page.controller.setEditing(false)
        caret(page, "wet", offset: 1)
        expect(width(page, "<b>") < 1, "while reading, the tags stay out of sight wherever the caret is")
        page.controller.setEditing(true)

        // A tag that's showing can be changed like any text, and is saved as typed. One typed into until it's
        // no tag shows as the text it is.
        let changed = Page("Press <kbd>K</kbd> now\n\nBody.\n")
        caret(changed, "<kbd>", offset: 2)
        changed.type("X")
        expectSaved(changed, "Press <kXbd>K</kbd> now\n\nBody.\n", "typing inside a tag changes the tag")
        caret(changed, "Body")
        expect(width(changed, "<kXbd>") > 10 && width(changed, "</kbd>") < 1, "what's no longer a tag stays in sight", "\(width(changed, "<kXbd>"))")

        // Find reads the page as it's read: words either side of a tag are found together, a tag's name isn't.
        let found = Page("Press <kbd>⌘</kbd><kbd>K</kbd> to search.\n\nBody.\n")
        found.controller.query = "⌘K to"
        found.controller.refreshFind()
        let together = found.controller.findCount
        found.controller.query = "kbd"
        found.controller.refreshFind()
        expect(together == 1 && found.controller.findCount == 0, "Find sees the words without the tags", "\(together) and \(found.controller.findCount)")

        // A table's cell and a callout show what the tags do; their Markdown is what's edited, tags and all.
        let cell = PageRenderer.cellText(InlineParser.parse("one<br>two <kbd>K</kbd>"), header: false, alignment: .left, theme: .paper, zoom: 1)
        expect(cell.string == "one\ntwo K", "a <br> in a table's cell breaks its line, and its tags don't show", cell.string)

        // A picture in a sentence: shown after its tag when its file is there, and its tag as typed when not.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hashbrown-inline-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let dot = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.systemOrange.setFill()
            rect.fill()
            return true
        }
        if let tiff = dot.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: folder.appendingPathComponent("dot_1.png"))
        }
        let pictured = Page("")
        let source = "Icon <img src=\"dot_1.png\" width=\"20\" alt=\"a*b\"> here and <img src=\"missing.png\"> there.\n\nBody.\n"
        pictured.controller.load(text: source, filename: "check.md", url: folder.appendingPathComponent("check.md"))
        caret(pictured, "Body")
        let after = index(pictured, "<img src=\"dot_1.png\" width=\"20\" alt=\"a*b\">") + "<img src=\"dot_1.png\" width=\"20\" alt=\"a*b\">".count
        let attachment = pictured.view.textStorage?.attribute(.attachment, at: after, effectiveRange: nil) as? NSTextAttachment
        expect(attachment?.bounds.size == CGSize(width: 20, height: 20) && width(pictured, "<img src=\"dot_1.png\" width=\"20\" alt=\"a*b\">") < 1,
               "a picture in a sentence is drawn at the size its tag gives", "\(String(describing: attachment?.bounds))")
        expect(width(pictured, "<img src=\"missing.png\">") > 50, "a picture that can't be found keeps its tag in sight")
        pictured.type("X", after: "there")
        expectSaved(pictured, source.replacingOccurrences(of: "there", with: "thereX"), "and an edit beside the pictures leaves their tags as written")
        // Deleting what the page shows for a tag (the picture, the line break) takes nothing from the file.
        let broken = Page("one<br>two\n")
        broken.view.setSelectedRange(NSRange(location: index(broken, "two"), length: 0))
        broken.view.deleteBackward(nil)
        expectSaved(broken, "one<br>two\n", "backspace over the line a <br> breaks leaves the <br> in the file")

        // A page full of them (Fixtures/inline-html.md; none of the seven READMEs has a tag inside a sentence):
        // one letter typed into each block in turn changes that block's line and no other.
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HashbrownCoreTests/Fixtures/inline-html.md")
        if let text = try? String(contentsOf: fixture, encoding: .utf8) {
            var wrong: [String] = []
            for needle in ["opens search", "Water is H", "A list item with", "A nested item, H", "A quote with", "An icon", "as a link", "Not tags", "plain words"] {
                let opened = Page(text)
                opened.type("X", after: needle)
                if opened.saved != text.replacingOccurrences(of: needle, with: needle + "X") { wrong.append(needle) }
            }
            expect(wrong.isEmpty, "a page of headings, lists, quotes and paragraphs with tags in them: typing in any block changes only its own line", "wrong after typing at: \(wrong)")
        } else {
            expect(false, "the page of inline tags is there to check", fixture.path)
        }

        // Tags that arrive on a page that had none (pasted Markdown) are left out of the layout like any others.
        let pasted = Page("Keep.\n")
        pasted.view.setSelectedRange(NSRange(location: (pasted.view.string as NSString).length, length: 0))
        _ = pasted.controller.paste("## Pasted\n\nPress <kbd>Q</kbd> to quit.\n")
        caret(pasted, "Keep")
        expect(pasted.saved == "Keep.\n\n## Pasted\n\nPress <kbd>Q</kbd> to quit.\n" && width(pasted, "<kbd>") < 1, "pasted Markdown keeps its tags, out of sight", "\(pasted.saved) \(width(pasted, "<kbd>"))")
        // A tag typed by hand is saved as typed, and is a tag the next time the page is drawn.
        let typed = Page("Text\n")
        typed.type(" <kbd>K</kbd>", after: "Text")
        expectSaved(typed, "Text <kbd>K</kbd>\n", "a tag typed on the page is saved as typed")
        typed.controller.sourceEdited(typed.saved)
        caret(typed, "Text")
        expect(width(typed, "<kbd>") < 1 && typed.view.string.contains("<kbd>K</kbd>"), "and is drawn as a tag when the page is next drawn")

        // A long page with tags in every paragraph: laid out about as fast as the same page in Markdown, and
        // typing in it stays quick.
        func timed(_ work: () -> Void) -> Double {
            let started = Date()
            work()
            return Date().timeIntervalSince(started) * 1000
        }
        func long(_ line: String) -> Page {
            Page((0..<1500).map { "Paragraph \($0) \(line) then more words to fill the line out.\n" }.joined(separator: "\n"))
        }
        /// One layout of the whole page from nothing: the glyphs made again (where tags are left out), then
        /// every line laid out.
        func layout(_ page: Page) -> Double {
            let whole = NSRange(location: 0, length: page.view.textStorage?.length ?? 0)
            page.view.layoutManager?.invalidateGlyphs(forCharacterRange: whole, changeInLength: 0, actualCharacterRange: nil)
            page.view.layoutManager?.invalidateLayout(forCharacterRange: whole, actualCharacterRange: nil)
            return timed { page.view.layoutManager?.ensureLayout(for: page.view.textContainer!) }
        }
        let plain = long("press `K` or **bold** and [a link](x.md)")
        let tagged = long("press <kbd>K</kbd> or <b>bold</b> and <a href=\"x.md\">a link</a>")
        // Each page five times, turn about, and the quickest of each: whatever else the Mac is doing only
        // ever adds to a time, so the quickest is the nearest to what the layout costs. One layout of each
        // was at the mercy of the moment, and failed two runs in eight on a bound it normally clears.
        // Measured this way the page with tags takes 2.4 to 2.5 times the Markdown page on a quiet Mac, and
        // 2.1 to 3.0 times with every core kept busy (sixteen runs). The bound is 3.5 times: tags getting
        // about 40% dearer than they are fails it, and a busy Mac doesn't.
        var plainTimes: [Double] = [], taggedTimes: [Double] = [], keystrokes: [Double] = []
        for _ in 0..<5 {
            plainTimes.append(layout(plain))
            taggedTimes.append(layout(tagged))
        }
        for round in 0..<3 {
            keystrokes.append(timed {
                tagged.type("X", after: "Paragraph \(700 + round) press")
                tagged.view.layoutManager?.ensureLayout(for: tagged.view.textContainer!)
            })
        }
        let plainBest = plainTimes.min() ?? 0, taggedBest = taggedTimes.min() ?? 0, keystroke = keystrokes.min() ?? 0
        let numbers = "layout \(taggedTimes.map { Int($0) }) ms with tags, \(plainTimes.map { Int($0) }) ms in Markdown; keystrokes \(keystrokes.map { Int($0) }) ms"
        expect(taggedBest < plainBest * 3.5 && keystroke < 100, "a long page with tags in every paragraph lays out and types quickly", numbers)
        print("      (1,500 paragraphs, quickest of five: layout \(Int(taggedBest)) ms with tags, \(Int(plainBest)) ms in Markdown; a keystroke \(Int(keystroke)) ms. All: \(numbers))")
    }

    /// An HTML block's source, edited in place under its drawing: opened by a click, the drawing following
    /// what's typed, applied as one step that changes that block's lines and nothing else.
    static func checkHTMLEditing() {
        func block(_ page: Page) -> HTMLBlockView? { page.controller.widgets.liveViews.compactMap { $0 as? HTMLBlockView }.first }
        func retype(_ view: HTMLBlockView, _ old: String, _ new: String) {
            let range = (view.editor.string as NSString).range(of: old)
            view.editor.insertText(new, replacementRange: range)
        }
        let source = "Intro.\n\n<p align=\"center\">  Centered <b>text</b>  </p>\n\n<!-- kept\n\n  as written -->\n\nBody.\n"
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let page = Page(source)
        window.contentView = page.view
        window.makeFirstResponder(page.view)
        guard let undo = page.view.undoManager, let view = block(page) else { return expect(false, "an HTML block is on the page to edit") }
        undo.groupsByEvent = false
        // Drawn once, as a page on screen has been: that's what puts the block's view on the page.
        page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)
        if let bitmap = page.view.bitmapImageRepForCachingDisplay(in: page.view.bounds) { page.view.cacheDisplay(in: page.view.bounds, to: bitmap) }
        view.layout(width: 600)
        let closed = view.fittingHeight
        expect(view.openEditor() && view.editing && view.editor.string == "<p align=\"center\">  Centered <b>text</b>  </p>", "Edit HTML opens the block's source, as written", view.editor.string)
        view.layout(width: 600)
        expect(view.fittingHeight > closed + 60 && window.firstResponder === view.editor, "the source opens under the drawing and takes the keyboard", "\(closed) then \(view.fittingHeight)")
        undo.beginUndoGrouping()
        retype(view, "Centered", "Middle")
        undo.endUndoGrouping()
        expect(view.find("Middle") == 1 && view.find("Centered") == 0 && page.saved == source.replacingOccurrences(of: "Centered", with: "Middle"),
               "the drawing follows what's typed, and the document has it as typed", "\(view.find("Middle")) \(view.find("Centered")) \(page.saved)")
        _ = view.textView(view.editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        view.layout(width: 600)
        expect(!view.editing && view.find("Centered") == 1 && view.fittingHeight == closed && page.saved == source && !undo.canUndo && window.firstResponder === page.view,
               "Esc closes the source, puts the drawing and the document back, and leaves nothing to undo", "\(view.editing) \(view.find("Centered")) \(view.fittingHeight)\n\(page.saved)")
        view.openEditor()
        undo.beginUndoGrouping()
        retype(view, "Centered", "Middle")
        undo.endUndoGrouping()
        // The edit's step is the first keystroke's; Apply adds none.
        view.apply()
        expectSaved(page, source.replacingOccurrences(of: "Centered", with: "Middle"), "Apply changes that block's lines and no others")
        expect(block(page)?.find("Middle") == 1 && block(page)?.editing == false && undo.undoActionName == "Edit HTML", "and the page shows the new HTML", undo.undoActionName)
        undo.undo()
        expectSaved(page, source, "one Undo takes the whole edit back")
        expect(block(page)?.find("Centered") == 1, "and the page shows the old HTML again")
        undo.redo()
        expectSaved(page, source.replacingOccurrences(of: "Centered", with: "Middle"), "and Redo applies it again")
        // The quote drafts below reuse this window for ordinary typing.
        undo.groupsByEvent = true

        // An edit that leaves the source as it was isn't an edit.
        let same = Page(source)
        block(same)?.openEditor()
        block(same)?.apply()
        expect(same.saved.isEmpty, "Apply with nothing changed saves nothing", same.saved)

        // What's typed is read as it would be in the file: no longer HTML, it's the Markdown it is.
        let turned = Page(source)
        block(turned)?.openEditor()
        if let view = block(turned) { view.editor.insertText("Plain **words** now.", replacementRange: NSRange(location: 0, length: (view.editor.string as NSString).length)) }
        block(turned)?.apply()
        expectSaved(turned, "Intro.\n\nPlain **words** now.\n\n<!-- kept\n\n  as written -->\n\nBody.\n", "source that's no longer HTML becomes the Markdown it is")
        expect(turned.controller.document.blocks.map(\.kindName) == ["paragraph", "paragraph", "html", "paragraph"], "as a paragraph on the page", "\(turned.controller.document.blocks.map(\.kindName))")
        turned.type("X", after: "now")
        expectSaved(turned, "Intro.\n\nPlain **words** nowX.\n\n<!-- kept\n\n  as written -->\n\nBody.\n", "which can be typed in")

        // In a quote, the block is edited where it is.
        let quoted = Page("> Look:\n>\n> <p align=\"center\">A</p>\n\nBody.\n")
        block(quoted)?.openEditor()
        if let view = block(quoted) { retype(view, ">A<", ">B<") }
        block(quoted)?.apply()
        expectSaved(quoted, "> Look:\n>\n> <p align=\"center\">B</p>\n\nBody.\n", "HTML inside a quote is edited in place")

        for cancel in [false, true] {
            let original = "> Look:\n>\n> <p align=\"center\">A</p>\n"
            let draft = Page(original)
            window.contentView = draft.view
            guard let html = block(draft) else { return expect(false, "HTML in a quote has an editor") }
            if !cancel { draft.type("X", after: "Look:") }
            html.openEditor()
            retype(html, ">A<", ">B<")
            if cancel {
                draft.type("X", after: "Look:")
                html.cancel()
            }
            let end = NSMaxRange((draft.view.string as NSString).range(of: "Look:X"))
            guard end != NSNotFound else { return expect(false, "the typed X is in the quote") }
            draft.view.setSelectedRange(NSRange(location: end, length: 0))
            draft.view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
            expectSaved(draft, cancel ? original : original.replacingOccurrences(of: ">A<", with: ">B<"),
                        "restoring a quote’s text respects a nested source edit or cancellation")
        }
        window.contentView = page.view

        // While reading, a click is for the link under it, not for the source.
        let reading = Page(source)
        reading.controller.setEditing(false)
        expect(block(reading)?.openEditor() == false && block(reading)?.editing == false, "while reading, the source doesn't open")

        // Format > Edit HTML opens the block the caret is at, or just after.
        let commanded = Page(source)
        commanded.view.setSelectedRange(NSRange(location: (commanded.view.string as NSString).range(of: "\u{FFFC}").location + 1, length: 0))
        commanded.controller.editSourceAtCaret()
        expect(block(commanded)?.editing == true, "the Edit HTML command opens the block at the caret")
        let elsewhere = Page(source)
        elsewhere.view.setSelectedRange(NSRange(location: 2, length: 0))
        elsewhere.controller.editSourceAtCaret()
        expect(block(elsewhere)?.editing == false, "and does nothing with the caret somewhere else")

        // A click anywhere on the block opens the source; on a picture, with that picture's tag selected.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hashbrown-edit-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let dot = NSImage(size: NSSize(width: 120, height: 80), flipped: false) { rect in
            NSColor.systemPurple.setFill()
            rect.fill()
            return true
        }
        if let tiff = dot.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: folder.appendingPathComponent("one.png"))
            try? png.write(to: folder.appendingPathComponent("two.png"))
        }
        let grid = "<p align=\"center\">\n  <a href=\"docs/\">Docs</a>\n  <img src=\"one.png\" width=\"120\">\n  <IMG width=\"120\" SRC=\"two.png\">\n</p>\n\nBody.\n"
        let clicked = Page("")
        let clickWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        clickWindow.contentView = clicked.view
        clicked.controller.load(text: grid, filename: "check.md", url: folder.appendingPathComponent("check.md"))
        clicked.view.layoutManager?.ensureLayout(for: clicked.view.textContainer!)
        if let bitmap = clicked.view.bitmapImageRepForCachingDisplay(in: clicked.view.bounds) { clicked.view.cacheDisplay(in: clicked.view.bounds, to: bitmap) }
        func pictures(in view: NSView) -> [HTMLPictureView] { view.subviews.flatMap { ($0 as? HTMLPictureView).map { [$0] } ?? pictures(in: $0) } }
        func fields(in view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? fields(in: $0) } }
        if let view = block(clicked), view.superview === clicked.view, let second = pictures(in: view).last, let text = fields(in: view).first, pictures(in: view).count == 2 {
            let onLink = clicked.view.convert(NSPoint(x: text.bounds.midX, y: text.bounds.midY), from: text)
            expect(clicked.view.hitTest(clicked.view.superview?.convert(onLink, from: clicked.view) ?? onLink) === view, "while editing, a click on a link in the block goes to the block")
            let point = second.convert(NSPoint(x: second.bounds.midX, y: second.bounds.midY), to: nil)
            if let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: clickWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                view.mouseDown(with: event)
            }
            let selected = view.editor.selectedRange()
            expect(view.editing && NSMaxRange(selected) <= (view.editor.string as NSString).length && (view.editor.string as NSString).substring(with: selected) == "<IMG width=\"120\" SRC=\"two.png\">",
                   "a click on a picture opens the source with that picture's tag selected", "\(view.editing) \(selected)")
        } else {
            expect(false, "the block and its two pictures are on the page to click", "\(String(describing: block(clicked)?.superview)) \(block(clicked).map { pictures(in: $0).count } ?? -1)")
        }

        expect(SlashCommand.matching("html").map(\.title) == ["HTML", "Centered Text", "Folding Section"]
               && SlashCommand.matching("details").first?.title == "Folding Section" && SlashCommand.matching("center").first?.title == "Centered Text",
               "/html lists HTML, centered text, and a folding section", "\(SlashCommand.matching("html").map(\.title))")
        for item in Insertable.htmlBlocks {
            guard let template = item.template else { expect(false, "\(item.title) has HTML to insert"); continue }
            let made = Page("Keep.\n")
            made.view.setSelectedRange(NSRange(location: (made.view.string as NSString).length, length: 0))
            made.controller.insert(item)
            let view = block(made)
            let selected = view.map { ($0.editor.string as NSString).substring(with: $0.editor.selectedRange()) }
            expect(made.saved == "Keep.\n\n\(template.source)\n" && made.controller.document.blocks.map(\.kindName) == ["paragraph", "html"],
                   "\(item.title) is inserted as one block of HTML, as written", made.saved)
            expect(view?.editing == true && selected == template.placeholder, "and opens in its editor with “\(template.placeholder)” selected", "\(String(describing: selected))")
        }
        let slashed = Page("Keep.\n")
        slashed.pressReturn(after: "Keep.")
        for key in ["/", "f", "o", "l", "d"] { slashed.type(key) }
        slashed.view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        expect(slashed.saved.contains("<details>\n<summary>Title</summary>") && !slashed.saved.contains("/fold") && block(slashed)?.editing == true, "/fold and Return makes a folding section", slashed.saved)
        _ = (window, clickWindow)
    }

    /// Raw HTML on the page. It's drawn, never rewritten: whatever is typed elsewhere, its lines are saved as
    /// they were.
    static func checkHTML() {
        func edited(_ markdown: String, after needle: String, _ expected: String, _ label: String) {
            let page = Page(markdown)
            page.type("X", after: needle)
            expectSaved(page, expected, label)
        }
        edited("<p align=\"center\">  Centered <b>text</b>  </p>\n\nBody.\n", after: "Body",
               "<p align=\"center\">  Centered <b>text</b>  </p>\n\nBodyX.\n", "typing under an HTML block leaves the HTML as written")
        edited("Intro.\n<div align=center>\n<IMG SRC=a.png>\n</div>\n\n<!-- a note\n\nwith a gap -->\n\nBody.\n", after: "Intro",
               "IntroX.\n<div align=center>\n<IMG SRC=a.png>\n</div>\n\n<!-- a note\n\nwith a gap -->\n\nBody.\n", "HTML that cuts into a paragraph, and a comment, stay as written")
        edited("> Look:\n>\n> <p align=\"center\"><a href=\"a.md\">A</a></p>\n\nBody.\n", after: "Look",
               "> LookX:\n>\n> <p align=\"center\"><a href=\"a.md\">A</a></p>\n\nBody.\n", "HTML in a quote survives an edit beside it")

        // The other apps' READMEs: one letter typed into the last Markdown paragraph changes that line alone.
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HashbrownCoreTests/Fixtures/readmes")
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "md" }
        expect(files.count == 7, "the seven READMEs are there to check", "\(files.count) in \(folder.path)")
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let source = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let paragraphs = MDDocument.parse(source).blocks.compactMap { block -> String? in
                guard case .paragraph(_, let inlines) = block, case .text(let text)? = inlines.first else { return nil }
                return String(text.prefix(14))
            }
            guard let needle = paragraphs.last(where: { source.components(separatedBy: $0).count == 2 }) else {
                expect(false, "\(file.lastPathComponent) has a paragraph to type in")
                continue
            }
            let page = Page(source)
            let widgets = page.controller.document.blocks.filter { $0.kindName == "html" }.count
            page.type("X", after: needle)
            let wanted = source.replacingOccurrences(of: needle, with: needle + "X")
            let changed = zip(source.components(separatedBy: "\n"), page.saved.components(separatedBy: "\n")).filter { $0 != $1 }.count
            expect(page.saved == wanted && widgets > 0, "\(file.lastPathComponent): typing in a paragraph changes one line, with \(widgets) HTML blocks around it",
                   "\(changed) lines differ; saved \(page.saved.count) characters, wanted \(wanted.count)")
        }

        // What's drawn: a picture's link and the text of a table's cells are there for VoiceOver and Find.
        let drawn = Page("<p align=\"center\"><a href=\"docs/\"><strong>Docs</strong></a> and more</p>\n\n<table><tr><td>Left cell</td><td>Right cell</td></tr></table>\n")
        drawn.controller.setEditing(false)
        drawn.view.setFrameSize(NSSize(width: 900, height: 2000))
        drawn.view.layoutManager?.ensureLayout(for: drawn.view.textContainer!)
        if let bitmap = drawn.view.bitmapImageRepForCachingDisplay(in: drawn.view.bounds) { drawn.view.cacheDisplay(in: drawn.view.bounds, to: bitmap) }
        let blocks = drawn.view.subviews.compactMap { $0 as? HTMLBlockView }
        expect(blocks.count == 2 && blocks.allSatisfy { $0.frame.height > 10 }, "each HTML block is on the page", "\(blocks.map(\.frame))")
        expect(blocks.map { $0.find("cell") } == [0, 2] && blocks.first?.find("docs") == 1, "Find looks inside HTML", "\(blocks.map { $0.find("cell") })")

        // Against the last commit, HTML is marked like any block: changed when its source differs, in any byte.
        let marked = Page("<p align=\"center\">New words</p>\n\n<p>Same</p>\n\nKept.\n")
        marked.controller.headBlocks = MDDocument.parse("<p align=\"center\">Old words</p>\n\n<p>Same</p>\n\nKept.\n").blocks.map { MarkdownSerializer.serialize([$0]) }
        marked.controller.compareWithHead()
        let ids = marked.controller.document.blocks.map(\.id.uuidString)
        expect(marked.controller.changes.count == 1 && marked.controller.changes[ids[0]] == .modified, "HTML that differs from the last commit is marked changed, and HTML that doesn't isn't", "\(marked.controller.changes)")

        // <details> is folded until its summary is pressed, and the page makes room when it opens.
        let folded = HTMLBlockView(blockID: UUID(), source: "<details>\n<summary>More</summary>\n<p>Hidden until opened.</p>\n</details>", baseURL: nil, theme: .paper, zoom: 1, onResize: {}, openLink: { _ in false })
        folded.layout(width: 600)
        let shut = folded.fittingHeight
        func buttons(in view: NSView) -> [NSButton] { view.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? buttons(in: $0) } }
        buttons(in: folded).first?.performClick(nil)
        folded.layout(width: 600)
        expect(shut > 10 && folded.fittingHeight > shut + 10 && folded.find("hidden") == 1, "a <details> opens when its summary is pressed", "\(shut) then \(folded.fittingHeight)")

        // A picture in a Markdown table's cell is shown, as a thumbnail, and keeps the cell's link.
        let shots = FileManager.default.temporaryDirectory.appendingPathComponent("hashbrown-pictures-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: shots) }
        let picture = NSImage(size: NSSize(width: 800, height: 400), flipped: false) { rect in
            NSColor.systemTeal.setFill()
            rect.fill()
            return true
        }
        if let tiff = picture.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: shots.appendingPathComponent("shot one.png"))
        }
        let cell = PageRenderer.cellText(InlineParser.parse("[![A shot](shot%20one.png)](full.png)"), header: false, alignment: .left, theme: .paper, zoom: 1, baseURL: shots)
        let shown = cell.length > 0 ? cell.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment : nil
        let size = shown?.bounds.size ?? .zero
        let link = cell.length > 0 ? cell.attribute(.link, at: 0, effectiveRange: nil) as? String : nil
        expect(size == CGSize(width: 220, height: 110) && link == "full.png", "a picture in a table cell is shown at thumbnail size and still links", "\(size) \(link ?? "no link") \(cell.string)")
        let missing = PageRenderer.cellText(InlineParser.parse("![Gone](nowhere.png)"), header: false, alignment: .left, theme: .paper, zoom: 1, baseURL: shots)
        expect(missing.string == "Gone", "and one that can't be found keeps its alt text", missing.string)
    }

    /// The sidebar's folders: scanned when first shown and when something in them changes, not each time the
    /// app comes to the front; and listed at once from the last scan's record.
    static func checkSidebarFolders() {
        let fm = FileManager.default
        let made = fm.temporaryDirectory.appendingPathComponent("hashbrown-sidebar-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: made.appendingPathComponent("sub"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: made) }
        // By its real path, which is how changes in it are reported.
        guard let real = realpath(made.path, nil) else { return expect(false, "a folder to list") }
        defer { free(real) }
        let folder = URL(fileURLWithPath: String(cString: real), isDirectory: true)
        func add(_ names: [String]) { for name in names { try? Data("x".utf8).write(to: folder.appendingPathComponent(name)) } }
        func wait(upTo seconds: Double, for done: () -> Bool) {
            let limit = Date().addingTimeInterval(seconds)
            while !done(), Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        let trees = FolderTrees.shared
        func listed() -> Int { trees.trees[folder]?.files.count ?? -1 }
        defer {
            trees.forget(folder)
            try? fm.removeItem(at: SidebarRecord.file(for: folder))
        }
        add(["a.md", "sub/b.md"])
        trees.show(folder)
        wait(upTo: 10) { listed() == 2 }
        expect(listed() == 2 && trees.scans[folder] == 1, "a folder is scanned when it's first shown", "\(listed()) files after \(trees.scans[folder] ?? 0) scans")

        // FSEvents can still deliver the two fixture writes after watching starts. Let their scan finish.
        wait(upTo: 2.5) { false }
        let before = trees.scans[folder] ?? 0
        // Coming back to the app is not a reason to scan it.
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        wait(upTo: 2.5) { false }
        expect(trees.scans[folder] == before, "coming back to Hashbrown doesn't scan a folder again", "\(trees.scans[folder] ?? 0) scans, was \(before)")

        // Files added by something else are picked up, all of them by one scan.
        add(["c.md", "sub/d.md", "e.md"])
        wait(upTo: 15) { listed() == 5 }
        wait(upTo: 3) { false }
        expect(listed() == 5 && trees.scans[folder] == before + 1, "three files added at once are listed after one more scan", "\(listed()) files after \(trees.scans[folder] ?? 0) scans, was \(before)")

        // The list is on record, and a window opening later (after a quit, say) has it before any scan is done.
        wait(upTo: 5) { SidebarRecord.read(folder)?.files.count == 5 }
        trees.forget(folder)
        expect(trees.trees[folder] == nil && SidebarRecord.read(folder)?.files.count == 5, "what a folder held is kept on record", "\(SidebarRecord.read(folder)?.files.count ?? -1) files on record")
        trees.show(folder)
        expect(listed() == 5, "and is shown the moment the folder is asked for again, before it has been scanned", "\(listed()) files")
        wait(upTo: 10) { trees.scans[folder] == 1 && listed() == 5 }

        // A workspace that includes JSON files lists them beside the Markdown, and finds them by name. The
        // other listing of the same folder, for workspaces that don't, is left as it was.
        add(["data.json", "sub/more.json"])
        let json = FolderTrees.withJSON
        defer {
            json.forget(folder)
            try? fm.removeItem(at: SidebarRecord.file(for: folder, json: true))
        }
        json.show(folder)
        wait(upTo: 10) { json.trees[folder]?.files.count == 7 }
        let names = (json.trees[folder]?.files ?? []).map(\.lastPathComponent).sorted()
        expect(names == ["a.md", "b.md", "c.md", "d.md", "data.json", "e.md", "more.json"], "with Include JSON Files on, a folder's JSON files are listed beside its Markdown", "\(names)")
        let found = json.trees[folder].flatMap { FolderScan.filter($0, query: "sub more") }?.files.map(\.lastPathComponent)
        expect(found == ["more.json"], "and the sidebar's search finds them", "\(found ?? [])")
        wait(upTo: 6) { false }
        expect(listed() == 5 && FolderTrees.markdown(in: folder).count == 5, "with it off, the same folder lists its Markdown only", "\(listed()) files")

        add(["report.html", "sub/summary.htm"])
        let html = FolderTrees.withHTML
        defer {
            html.forget(folder)
            try? fm.removeItem(at: SidebarRecord.file(for: folder, html: true))
        }
        html.show(folder)
        wait(upTo: 10) { html.trees[folder]?.files.count == 7 }
        expect((html.trees[folder]?.files ?? []).map(\.lastPathComponent).sorted() == ["a.md", "b.md", "c.md", "d.md", "e.md", "report.html", "summary.htm"],
               "Include HTML Files lists .html and .htm beside Markdown")
        expect(html.trees[folder].flatMap { FolderScan.filter($0, query: "summary") }?.files.map(\.lastPathComponent) == ["summary.htm"],
               "the sidebar search finds an HTML file")
        wait(upTo: 5) { SidebarRecord.read(folder, html: true)?.files.count == 7 }
        expect(SidebarRecord.read(folder, html: true)?.files.count == 7 && SidebarRecord.read(folder)?.files.count == 5,
               "HTML and Markdown listings keep separate cached records")
        add(["sub/changed.html"])
        wait(upTo: 15) { html.trees[folder]?.files.count == 8 }
        expect(html.trees[folder]?.files.count == 8, "the HTML listing follows a new file through its watcher")
        expect(FolderTrees.listing(json: true, html: true) === FolderTrees.withJSONAndHTML,
               "a workspace can list JSON and HTML together")

        // The switch is the workspace's own, saved with it; a workspace saved before there was one reads as off.
        let older = try? JSONDecoder().decode([Workspace].self, from: Data(#"[{"name":"Notes","folders":["file:///tmp/notes/"],"expanded":["file:///tmp/notes/"]}]"#.utf8))
        expect(older?.count == 1 && older?.first?.includeJSON == false && older?.first?.includeHTML == false && older?.first?.name == "Notes" && older?.first?.folders.count == 1 && older?.first?.expanded.count == 1,
               "a workspace saved before the JSON switch opens with it off, and all else as it was", "\(String(describing: older))")
        var switched = Workspace()
        switched.add([folder])
        switched.name = "With JSON"
        switched.includeJSON = true
        switched.includeHTML = true
        let reread = (try? JSONEncoder().encode(switched)).flatMap { try? JSONDecoder().decode(Workspace.self, from: $0) }
        expect(reread == switched && reread?.includeJSON == true && reread?.includeHTML == true && Workspace().includeJSON == false && Workspace().includeHTML == false,
               "a saved workspace carries both switches, and a new one starts with them off")

        // Hide Folder: a workspace leaves a folder out, by the address its row has. From here the folder holds
        // a.md, c.md, e.md and sub/b.md, sub/d.md (and two JSON files the plain listing doesn't show).
        guard let sub = trees.trees[folder]?.children?.first(where: { $0.name == "sub" })?.url else { return expect(false, "the folder to hide is listed") }
        var hiding = Workspace()
        hiding.add([folder])
        hiding.hidden.insert(sub)
        var without: FolderTrees! = FolderTrees.listing(json: hiding.includeJSON, hidden: hiding.hidden)
        func shown() -> [String] { (without.trees[folder]?.files ?? []).map(\.lastPathComponent).sorted() }
        without.show(folder)
        expect(shown() == ["a.md", "c.md", "e.md"], "a folder just hidden is gone from the list at once, before the scan", "\(shown())")
        wait(upTo: 10) { SidebarRecord.read(folder, hidden: [sub.path]) != nil }
        expect(shown() == ["a.md", "c.md", "e.md"] && without.scans[folder] == 1 && SidebarRecord.read(folder, hidden: [sub.path])?.files.count == 3,
               "and the scan that follows lists the folder without it, and puts that on record", "\(shown()) after \(without.scans[folder] ?? 0) scans")
        expect(without.trees[folder].flatMap { FolderScan.filter($0, query: "sub") } == nil && without.trees[folder].flatMap { FolderScan.filter($0, query: "b.md") } == nil,
               "the sidebar's search finds nothing in a hidden folder")
        expect(SidebarRecord.read(folder) == nil, "a listing that hides nothing doesn't take that record for its own")

        // A change inside it is no reason to scan: the listing that doesn't hide it picks the file up, this one stays as it is.
        add(["sub/new.md"])
        wait(upTo: 15) { listed() == 6 }
        wait(upTo: 2.5) { false }
        expect(listed() == 6 && without.scans[folder] == 1 && shown().count == 3, "a file added inside a hidden folder doesn't have the rest scanned again",
               "\(without.scans[folder] ?? 0) scans, \(shown()); the other listing has \(listed()) files")
        // A change anywhere else still is.
        add(["f.md"])
        wait(upTo: 15) { shown().count == 4 }
        expect(shown() == ["a.md", "c.md", "e.md", "f.md"], "and a file added beside it is listed as before", "\(shown())")

        // Marks: a file in a hidden folder has no row, and puts no dot on the folders above it.
        if GitTool.available, plainGit(folder, ["init", "-q"]) != nil {
            let inside = sub.standardizedFileURL.path + "/"
            wait(upTo: 15) { without.status.count == 4 && trees.status.keys.contains { $0.hasPrefix(inside) } }
            expect(without.status.count == 4 && !without.status.keys.contains { $0.hasPrefix(inside) } && trees.status.keys.contains { $0.hasPrefix(inside) },
                   "new files are marked, but not the ones in a hidden folder", "\(without.status.keys.sorted())")
        }

        // The sidebar itself, in a window that's never put on screen: it asks for its own workspace's listing.
        // (A second hidden folder, so the listing is one nothing else here has asked for.)
        var viewed = Workspace()
        viewed.add([folder])
        viewed.hidden = [sub, folder.appendingPathComponent("elsewhere", isDirectory: true)]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: FolderSidebar(workspace: .constant(viewed), query: .constant(""), current: nil, searchRequests: 0))
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        func inSidebar() -> [String] { (FolderTrees.listing(json: false, hidden: viewed.hidden).trees[folder]?.files ?? []).map(\.lastPathComponent).sorted() }
        wait(upTo: 10) { inSidebar().count == 4 }
        expect(inSidebar() == ["a.md", "c.md", "e.md", "f.md"], "a sidebar whose workspace hides a folder lists the others", "\(inSidebar())")
        if let path = ProcessInfo.processInfo.environment["HASHBROWN_SIDEBAR_PICTURE"], let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
            try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        window.contentView = nil

        // Shown again, the folder is back with what's in it: a workspace that hides nothing has the plain listing.
        hiding.hidden.remove(sub)
        expect(FolderTrees.listing(json: hiding.includeJSON, hidden: hiding.hidden) === trees && listed() == 7, "a folder shown again is listed with everything in it", "\(listed()) files")
        // And the listing nobody shows any more is let go, with its watch.
        weak var gone = without
        without.forget(folder)
        without = nil
        wait(upTo: 3) { gone == nil }
        expect(gone == nil, "a listing no sidebar shows any more is let go")

        // Hidden folders are the workspace's own, saved with it, and named from the folder they're in.
        let deeper = folder.appendingPathComponent("sub/deeper", isDirectory: true)
        try? fm.createDirectory(at: deeper, withIntermediateDirectories: true)
        hiding.hidden = [sub, deeper]
        hiding.name = "Hiding"
        let kept = (try? JSONEncoder().encode(hiding)).flatMap { try? JSONDecoder().decode(Workspace.self, from: $0) }
        expect(kept == hiding && kept?.hidden.count == 2 && older?.first?.hidden.isEmpty == true && Workspace().hidden.isEmpty,
               "a saved workspace carries its hidden folders; an older one, and a new one, hide none")
        expect(hiding.hiddenByName.map(\.name) == ["\(folder.lastPathComponent)/sub", "\(folder.lastPathComponent)/sub/deeper"], "hidden folders are named from the folder they're in",
               "\(hiding.hiddenByName.map(\.name))")
        // Renamed, moved or deleted, a hidden folder has nothing to show: the menu lists the ones that are there.
        try? fm.removeItem(at: deeper)
        expect(hiding.hiddenByName.map(\.name) == ["\(folder.lastPathComponent)/sub"] && hiding.hidden.count == 2,
               "a hidden folder that's no longer there isn't offered to show, and stays hidden for when it's back", "\(hiding.hiddenByName.map(\.name))")
        hiding.remove(folder)
        expect(hiding.folders.isEmpty && hiding.hidden.isEmpty, "a folder taken out of the sidebar takes its hidden folders with it")
    }

    @MainActor private final class SidebarJumpState: ObservableObject {
        @Published var workspace: Workspace
        @Published var current: URL
        @Published var generation = 0
        @Published var outlineHeight: CGFloat = OutlineSplit.savedHeight()
        @Published var outlineExpanded = true
        @Published var query = ""
        var height: CGFloat = 640
        let page = PageController()

        init(folder: URL, current: URL) {
            var workspace = Workspace()
            workspace.add([folder])
            self.workspace = workspace
            self.current = current
        }
    }

    @MainActor private struct SidebarJumpView: View {
        @ObservedObject var state: SidebarJumpState

        var body: some View {
            DocumentSidebar(workspace: $state.workspace, query: $state.query, current: state.current, searchRequests: 0,
                            page: state.page, outlineHeight: $state.outlineHeight, outlineExpanded: $state.outlineExpanded)
                .id(state.generation)
                .frame(width: 280, height: state.height)
        }
    }

    /// B6.1: the Outline and the file list share the sidebar by what they hold. Measured on the real list (its
    /// table's rows) and the real Outline (its scroll view), in a window that's never shown.
    static func checkOutlineSplitsByContent() {
        let fm = FileManager.default
        let made = fm.temporaryDirectory.appendingPathComponent("hashbrown-outline-split-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: made, withIntermediateDirectories: true)
        let folder = made.resolvingSymlinksInPath()
        defer {
            FolderTrees.shared.forget(folder)
            try? fm.removeItem(at: made)
            try? fm.removeItem(at: SidebarRecord.file(for: folder))
            UserDefaults.hashbrown.removeObject(forKey: OutlineSplit.key)
        }
        func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
            ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
        }
        /// The list's rows and how many are wholly on screen; the Outline's height on screen and its rows' full height.
        func layout(files: Int, headings: Int, height: CGFloat) -> (rows: Int, shown: Int, list: CGFloat, outline: CGFloat, outlineFull: CGFloat) {
            for old in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: old) }
            for index in 0..<files { try? Data("# F\n".utf8).write(to: folder.appendingPathComponent(String(format: "file-%02d.md", index))) }
            FolderTrees.shared.forget(folder)
            try? fm.removeItem(at: SidebarRecord.file(for: folder))
            let state = SidebarJumpState(folder: folder, current: folder.appendingPathComponent("file-00.md"))
            state.height = height
            state.outlineHeight = 240
            state.page.load(text: (1...headings).map { "## Heading \($0)\n\nText.\n" }.joined(separator: "\n"), filename: "page.md", url: nil)
            let hosting = NSHostingView(rootView: SidebarJumpView(state: state))
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 280, height: height), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = hosting
            let deadline = Date().addingTimeInterval(10)
            while FolderTrees.shared.trees[folder]?.files.count != files && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            finishQueuedWork()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            hosting.layoutSubtreeIfNeeded()
            defer { window.contentView = nil }
            guard let table = views(NSTableView.self, in: hosting).first, let clip = table.enclosingScrollView?.contentView,
                  let outline = views(NSScrollView.self, in: hosting).first(where: { !($0.documentView is NSTableView) }) else { return (0, 0, 0, 0, 0) }
            let rows = table.numberOfRows
            let shown = (0..<rows).filter { table.rect(ofRow: $0).maxY <= clip.bounds.maxY + 0.5 }.count
            return (rows, shown, clip.bounds.height, outline.contentView.bounds.height, outline.documentView?.bounds.height ?? 0)
        }

        // The audit's report: three files and a long outline. The Outline takes what the list doesn't use
        // (14 rows below the workspace header, search field and four rows of files).
        let few = layout(files: 3, headings: 35, height: 640)
        expect(few.rows == 4 && few.shown == 4 && few.outline >= 14 * OutlineSplit.row,
               "a short file list keeps every row and the Outline takes the rest of the sidebar",
               "\(few.shown) of \(few.rows) rows on screen, Outline \(few.outline) points of \(few.outlineFull)")
        // A long list and three headings: the Outline is as tall as its rows, and the list has the rest.
        let long = layout(files: 60, headings: 3, height: 640)
        expect(long.outline >= long.outlineFull - 1 && long.outline < long.outlineFull + OutlineSplit.row && long.list > 640 - 28 - 38 - 8 - OutlineSplit.outline(3) - 30,
               "a short Outline is as tall as its headings and gives the file list the rest",
               "Outline \(long.outline) for \(long.outlineFull) of rows, list \(long.list)")
        // The audit's short window: every row of a short list stays on screen; the Outline gives up its room first.
        let short = layout(files: 3, headings: 35, height: 280)
        expect(short.rows == 4 && short.shown == 4, "in a short sidebar the file list keeps its rows and the Outline shrinks",
               "\(short.shown) of \(short.rows) rows on screen, list \(short.list), Outline \(short.outline)")
        // Both long: the height it was dragged to (240), in whole rows.
        let both = layout(files: 60, headings: 35, height: 640)
        expect(both.outline == OutlineSplit.height(240, in: 640, list: .infinity, outline: .infinity) - OutlineSplit.folded
               && both.outline.truncatingRemainder(dividingBy: OutlineSplit.row) == 0,
               "with both long, the Outline keeps the height it was given, in whole rows", "Outline \(both.outline)")
    }

    /// B6.2: a file opened on its own offers its folder, and the file kinds the list shows are on the sidebar.
    /// B8.8: the Markdown pane colours Markdown's marks in the theme's code colours, as layout-only colours, and
    /// again as it's typed in.
    static func checkSourcePaneColours() {
        let source = SourceTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        source.string = "# Title\n\nSome `code` here.\n"
        let theme = HBTheme.all.first { $0.id == "synthwave-84" } ?? .paper
        source.colourMarkdown(theme: theme)
        func colour(at words: String) -> NSColor? {
            let at = (source.string as NSString).range(of: words).location
            return source.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: at, effectiveRange: nil) as? NSColor
        }
        expect(colour(at: "# Title") == theme.color(for: .keyword) && colour(at: "`code`") == theme.color(for: .string) && colour(at: "Some") == nil,
               "the Markdown pane colours a heading and inline code, and leaves the words alone")
        expect(source.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor != theme.color(for: .keyword),
               "as colours of the layout, not of the text")
        source.string = "Plain.\n\n## Added\n"
        source.colourMarkdown(theme: theme)
        expect(colour(at: "Plain") == nil && colour(at: "## Added") == theme.color(for: .keyword), "and colours a changed text afresh")
    }

    /// B8.7: Settings says when .md files already open in Hashbrown: the handler the system names has its identifier.
    static func checkKnowsItOpensMarkdown() {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("hashbrown-handler-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: folder) }
        func app(_ name: String, _ identifier: String) -> URL {
            let url = folder.appendingPathComponent("\(name).app")
            try? fm.createDirectory(at: url.appendingPathComponent("Contents"), withIntermediateDirectories: true)
            let plist = ["CFBundleIdentifier": identifier, "CFBundlePackageType": "APPL"] as NSDictionary
            plist.write(to: url.appendingPathComponent("Contents/Info.plist"), atomically: true)
            return url
        }
        let own = AppIdentity.bundle
        let ours = app("Ours", own), theirs = app("Theirs", "com.example.editor")
        expect(AppState.opensMarkdown(handler: ours, own: own) && !AppState.opensMarkdown(handler: theirs, own: own)
               && !AppState.opensMarkdown(handler: nil, own: own),
               "Settings knows whether .md files open in Hashbrown, by the handler's identifier")
    }

    /// B8.6: Hashbrown Help lists the menus' commands with their keys, read from the menus themselves.
    static func checkHelpPage() {
        let main = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = NSMenu(title: title)
            items.forEach { top.submenu?.addItem($0) }
            main.addItem(top)
        }
        let export = NSMenuItem(title: "Export as PDF…", action: nil, keyEquivalent: "e")
        export.keyEquivalentModifierMask = [.command, .shift]
        let next = NSMenuItem(title: "Next Change", action: nil, keyEquivalent: "]")
        next.keyEquivalentModifierMask = [.control, .command]
        let recent = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recent.submenu = NSMenu()
        recent.submenu?.addItem(NSMenuItem(title: "Clear Menu", action: nil, keyEquivalent: "k"))
        menu("File", [NSMenuItem(title: "Open…", action: nil, keyEquivalent: "o"), export, recent, NSMenuItem(title: "No Keys", action: nil, keyEquivalent: "")])
        menu("Edit", [next, NSMenuItem(title: "Paste and Match Style", action: nil, keyEquivalent: "V")])
        menu("Window", [NSMenuItem(title: "Nothing here", action: nil, keyEquivalent: "")])
        let help = HelpDocument.text(menu: main)
        let rows = ["| ⌘O | Open… |", "| ⇧⌘E | Export as PDF… |", "| ⌘K | Open Recent › Clear Menu |", "| ⌃⌘] | Next Change |", "| ⇧⌘V | Paste and Match Style |"]
        expect(rows.allSatisfy(help.contains) && help.contains("## File") && help.contains("## Edit") && !help.contains("Window") && !help.contains("No Keys"),
               "Hashbrown Help lists each menu's commands with their keys, and leaves out the ones with none", help)
        let page = Page(help)
        expect(page.controller.document.blocks.contains { if case .table = $0 { return true }; return false }, "and it reads as tables on the page")
    }

    /// B8.4: a picture that isn't there is a dashed box with its note, not a line of italic text.
    static func checkMissingPicturePlaceholder() {
        let view = ImageBlockView(alt: "Missing image", url: "does-not-exist.png", baseURL: FileManager.default.temporaryDirectory, theme: .paper, zoom: 1)
        view.layout(width: 600)
        let box = view.placeholder
        var border = 0
        if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
            // The box's right edge, top to bottom: drawn pixels (the dashes) where nothing was drawn before.
            for y in 0..<bitmap.pixelsHigh {
                for x in Int((box.maxX - 2) * scale)..<min(bitmap.pixelsWide, Int(box.maxX * scale)) {
                    if let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.5 { border += 1 }
                }
            }
        }
        expect(view.fittingHeight >= 44 && box.width < 600 && border > 10,
               "a missing picture is a dashed box as wide as its note", "height \(view.fittingHeight), box \(box), border pixels \(border)")
    }

    /// Turning web images off takes effect on the open page: a picture fetched earlier in this run is a "not loaded"
    /// box too, not drawn from the cache. (On m1 the switch redrew the page with the picture still there.)
    static func checkWebImagesOffHidesFetchedOnes() {
        let url = "https://example.invalid/fetched.png"
        let saved = AppState.shared.remoteImages
        defer { AppState.shared.remoteImages = saved; ImageBlockView.cache.removeObject(forKey: NSURL(string: url)!) }
        ImageBlockView.cache.setObject(NSImage(size: NSSize(width: 8, height: 8)), forKey: NSURL(string: url)!)
        AppState.shared.remoteImages = false
        let off = ImageBlockView(alt: "Fetched", url: url, baseURL: nil, theme: .paper, zoom: 1)
        expect(off.toolTip?.hasPrefix("Web images are off") == true, "with web images off, a picture already fetched shows as not loaded",
               "tooltip \(off.toolTip ?? "nil")")
        let tag = HTMLPictureView(HTMLPicture(source: url, alt: "Fetched"), context: HTMLContext(baseURL: nil, theme: .paper, zoom: 1))
        expect(tag.toolTip?.hasPrefix("Web images are off") == true, "and so does one in an HTML <img>", "tooltip \(tag.toolTip ?? "nil")")
        AppState.shared.remoteImages = true
        let on = ImageBlockView(alt: "Fetched", url: url, baseURL: nil, theme: .paper, zoom: 1)
        expect(on.toolTip == nil, "and with them on, it's drawn from the cache", "tooltip \(on.toolTip ?? "nil")")
    }

    /// View › Theme › Match System after Dark gives the window the Mac's look again. (On m1 the window in front stayed
    /// dark on a light Mac: SwiftUI's `preferredColorScheme(nil)` didn't take back the dark it had set.)
    static func checkMatchSystemTakesBackTheWindowsLook() {
        let saved = AppState.shared.appearance
        AppState.shared.watchMacLook()
        let hosting = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "# Look\n")), fileURL: nil))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 400),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer {
            AppState.shared.appearance = saved
            window.contentView = nil
            window.close()
        }
        func settle() { for _ in 0..<10 { RunLoop.main.run(until: Date().addingTimeInterval(0.03)); window.layoutIfNeeded() } }
        func look() -> NSAppearance.Name? { window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) }
        let mac = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        let other: AppState.Appearance = mac == .darkAqua ? .paper : .dark
        settle()
        AppState.shared.appearance = other
        settle()
        let picked = look()
        AppState.shared.appearance = .system
        settle()
        expect(picked != mac && look() == mac, "Match System after an Always look gives the window the Mac's look again",
               "Mac \(String(describing: mac)), picked \(String(describing: picked)), then \(String(describing: look()))")
    }

    /// B8.3: an HTML block is a named group, and a `<details>` summary's button is read with its summary and
    /// whether it's open, in Read and in Edit. (On the audit's page these were an unnamed unknown element and an
    /// unnamed button.)
    static func checkHTMLBlocksNamed() {
        for editing in [false, true] {
            let page = Page("Before.\n\n<details>\n<summary>Agent reasoning</summary>\n\nHidden words.\n\n</details>\n\nAfter.\n")
            page.controller.setEditing(editing)
            finishQueuedWork()
            let tree = accessibilityTree(page.view)
            let unnamed = tree.filter { ($0.role == "AXUnknown" || $0.role == "AXButton") && $0.label.isEmpty }
            expect(tree.contains { $0.role == "AXGroup" && $0.label == "HTML block" } && tree.contains { $0.role == "AXButton" && $0.label == "Agent reasoning" }
                   && unnamed.isEmpty, "an HTML block is a named group and its details button reads its summary (\(editing ? "Edit" : "Read"))",
                   "\(tree.filter { $0.role != "AXStaticText" })")
        }
    }

    /// B8.1: Save Workspace's name field has a name of its own. (The Settings switches and pop-ups are SwiftUI's,
    /// named only on screen: the test Mac reads them.)
    static func checkWorkspaceFieldNamed() {
        var workspace = Workspace()
        workspace.name = "Reports"
        let field = Workspace.nameField(for: workspace)
        expect(field.accessibilityLabel() == "Workspace name" && field.stringValue == "Reports" && field.placeholderString == "Workspace name",
               "Save Workspace's field is named for VoiceOver and starts with the workspace's name", "\(field.accessibilityLabel() ?? "nil")")
    }

    /// Save Workspace is a sheet in the theme: a name another saved workspace has is a Replace, said in the
    /// sheet rather than in a second alert, and its field is AppKit's, named, holding the suggested name.
    static func checkSaveWorkspaceSheet() {
        var workspace = Workspace()
        workspace.folders = [URL(fileURLWithPath: "/tmp/site"), URL(fileURLWithPath: "/tmp/notes")]
        workspace.hidden = [URL(fileURLWithPath: "/tmp/site/build")]
        var other = Workspace()
        other.name = "Site docs"
        let replacing = SaveWorkspaceSheet.outcome("  Site docs ", workspace: workspace, saved: [other])
        expect(replacing?.name == "Site docs" && replacing?.replaces == true, "a name another saved workspace has, trimmed, is a Replace",
               "\(String(describing: replacing))")
        expect(SaveWorkspaceSheet.outcome("Reports", workspace: workspace, saved: [other])?.replaces == false
               && SaveWorkspaceSheet.outcome(" \n", workspace: workspace, saved: [other]) == nil,
               "a new name replaces nothing, and a blank one saves nothing")
        var own = workspace
        own.name = "Site docs"
        expect(SaveWorkspaceSheet.outcome("Site docs", workspace: own, saved: [own])?.replaces == false, "nor does saving a workspace under its own name")
        let sheet = hosted(SaveWorkspaceSheet(workspace: workspace, theme: .dark, saved: [other]) { _ in }, dark: true)
        func field(_ view: NSView) -> NSTextField? { (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap(field).first }
        let name = field(sheet.hosting)
        expect(name?.accessibilityLabel() == "Workspace name" && name?.stringValue == "site" && name?.textColor == HBTheme.dark.ink,
               "the sheet's field is named, suggests the first folder's name, and is in the theme's ink",
               "\(String(describing: name?.accessibilityLabel())), \(name?.stringValue ?? "no field")")
        sheet.window.contentView = nil
    }

    static func checkSidebarOffersFolderAndKinds() {
        let fm = FileManager.default
        let made = fm.temporaryDirectory.appendingPathComponent("hashbrown-sidebar-kinds-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: made, withIntermediateDirectories: true)
        let folder = made.resolvingSymlinksInPath()
        let file = folder.appendingPathComponent("notes.md")
        try? Data("# Notes\n".utf8).write(to: file)
        defer {
            for json in [false, true] { FolderTrees.listing(json: json).forget(folder) }
            try? fm.removeItem(at: made)
            for json in [false, true] { try? fm.removeItem(at: SidebarRecord.file(for: folder, json: json)) }
        }
        // (The "No Folders" note's button is SwiftUI's own, which a window off screen doesn't expose: this is its folder.)
        expect(Workspace.folder(of: file) == folder && Workspace.folder(of: nil) == nil,
               "a file opened on its own offers its own folder for the sidebar; a new page offers none",
               "\(String(describing: Workspace.folder(of: file)))")

        let state = SidebarJumpState(folder: folder, current: file)
        let hosting = NSHostingView(rootView: SidebarJumpView(state: state))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 280, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        defer { window.contentView = nil }
        finishQueuedWork()
        hosting.layoutSubtreeIfNeeded()
        func popups(in view: NSView) -> [NSPopUpButton] {
            ((view as? NSPopUpButton).map { [$0] } ?? []) + view.subviews.flatMap(popups)
        }
        func textFields(in view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(textFields)
        }
        // Its items are SwiftUI's, filled only as the menu opens on screen: the test Mac picks them.
        let field = textFields(in: hosting).first { $0.placeholderString == "Search folders and files" }
        let fieldY = field?.convert(field?.bounds ?? .zero, to: nil).midY ?? 99
        let kinds = popups(in: hosting).first { abs($0.convert($0.bounds, to: nil).midY - fieldY) < 4 }
        expect(field != nil && kinds != nil,
               "the sidebar has a File Kinds menu beside its search field", "field \(String(describing: field?.frame)), popups \(popups(in: hosting).map(\.frame))")
    }

    /// B6.3: Search in Files lists the lines that hold the words, under their files, and a line opens the file there.
    /// A page keeps only the blocks of the document it shows, once its undo history is gone: kept from every
    /// reload, 500 reloads of an 80 KB page held 251,001 blocks, 289 MB, and a key took five times as long
    /// (measured 2026-12-13). Undo after the last reload still brings a deleted table back.
    static func checkThePageLetsOldBlocksGo() {
        let text = "Before.\n\n| a | b |\n|---|---|\n| 1 | 2 |\n"
        let page = Page(text)
        func kept() -> String { "\(page.controller.archive.count) kept for \(page.controller.document.blocks.count) on the page" }
        for round in 1...30 { page.controller.load(text: text + "\nLine \(round).\n", filename: "check.md", url: nil) }
        expect(page.controller.archive.count <= page.controller.document.blocks.count,
               "a page another app rewrote 30 times keeps only the blocks it shows", kept())
        for round in 1...30 { page.controller.sourceEdited(text + "\nTyped \(round).\n") }
        expect(page.controller.archive.count <= page.controller.document.blocks.count,
               "and so does one typed in 30 times in Markdown Beside the Page", kept())

        page.controller.load(text: text, filename: "check.md", url: nil)
        page.controller.setEditing(true)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        window.makeFirstResponder(page.view)
        page.view.undoManager!.groupsByEvent = false
        page.view.undoManager!.beginUndoGrouping()
        page.view.setSelectedRange(NSRange(location: 0, length: (page.view.string as NSString).length))
        page.view.deleteBackward(nil)
        page.view.undoManager!.endUndoGrouping()
        expectSaved(page, "", "deleting a reloaded page with a table in it")
        page.view.undoManager!.undo()
        expectSaved(page, text, "and undo brings the table back, its block still kept")
        window.contentView = nil
    }

    /// A block deleted from the page takes its view with it: a deleted table stayed drawn over the text that moved
    /// up under it, through typing and scrolling (seen on macOS 27.2.1, 2026-12-13). Undo draws it again.
    static func checkADeletedBlocksViewGoes() {
        let text = "Before.\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n> [!NOTE]\n> Mind the gap.\n\n```mermaid\nflowchart TD\nA --> B\n```\n\n<p align=\"center\">Centered</p>\n\n---\n\nAfter.\n"
        let page = Page(text)
        let view = page.view
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 1200), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view
        window.makeFirstResponder(view)
        view.undoManager!.groupsByEvent = false
        func draw() {
            view.layoutManager?.ensureLayout(for: view.textContainer!)
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) { view.cacheDisplay(in: view.bounds, to: bitmap) }
        }
        func shown() -> [String] { view.subviews.filter { $0 is PageWidget }.map { String(describing: type(of: $0)) }.sorted() }
        func delete(_ range: NSRange) {
            view.undoManager!.beginUndoGrouping()
            view.setSelectedRange(range)
            view.deleteBackward(nil)
            view.undoManager!.endUndoGrouping()
            draw()
        }
        draw()
        let all = shown()
        expect(all.count == 5, "a table, a callout, a diagram, HTML and a divider are drawn on the page", "\(all)")

        // The table alone, then everything.
        let table = (view.string as NSString).range(of: "\u{FFFC}")
        delete(NSRange(location: table.location, length: 2))
        expect(!page.saved.contains("| a |") && shown() == all.filter { $0 != "TableBlockView" },
               "a deleted table's view leaves the page, and no other block's does", "\(shown())\n\(page.saved)")
        view.undoManager!.undo()
        draw()
        expect(page.saved == text && shown() == all, "undo brings the table back and draws it again", "\(shown())\n\(page.saved)")
        delete(NSRange(location: 0, length: (view.string as NSString).length))
        expect(shown().isEmpty, "with the whole page deleted, no block's view is left", "\(shown())")
        view.undoManager!.undo()
        draw()
        expect(page.saved == text && shown() == all, "and undo draws them all again", "\(shown())\n\(page.saved)")

        // A table just inserted has the caret in its first cell; undone, the page has the keyboard again.
        let made = Page("Before.\n")
        window.contentView = made.view
        window.makeFirstResponder(made.view)
        made.view.undoManager!.groupsByEvent = false
        made.view.setSelectedRange(NSRange(location: 7, length: 0))
        made.view.undoManager!.beginUndoGrouping()
        made.controller.insert(.table)
        made.view.undoManager!.endUndoGrouping()
        func tables() -> [TableBlockView] { made.view.subviews.compactMap { $0 as? TableBlockView } }
        // A window that's never shown doesn't draw by itself, which is what puts the new table on the page.
        if let bitmap = made.view.bitmapImageRepForCachingDisplay(in: made.view.bounds) { made.view.cacheDisplay(in: made.view.bounds, to: bitmap) }
        tables().first?.focusFirstCell()
        let cell = window.firstResponder as? NSView
        expect(tables().first.map { cell?.isDescendant(of: $0) == true } == true, "a new table takes the caret", "\(String(describing: cell))")
        made.view.undoManager!.undo()
        made.view.layoutManager?.ensureLayout(for: made.view.textContainer!)
        finishQueuedWork()
        expect(tables().isEmpty && window.firstResponder === made.view, "undone, its view goes and the page has the keyboard",
               "\(tables().count) tables, \(String(describing: window.firstResponder))")
        expectSaved(made, "Before.\n", "and the page is as it was")
        window.contentView = nil
    }

    /// B7.6: a file read here and changed since by another app is marked in the sidebar until it's read again.
    static func checkUnreadMarks() {
        let fm = FileManager.default
        let made = fm.temporaryDirectory.appendingPathComponent("hashbrown-unread-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: made, withIntermediateDirectories: true)
        let folder = made.resolvingSymlinksInPath()
        let (a, b) = (folder.appendingPathComponent("a.md"), folder.appendingPathComponent("b.md"))
        for file in [a, b] { try? Data("# Report\n".utf8).write(to: file) }
        let trees = FolderTrees.shared
        defer {
            trees.release(folder)
            try? fm.removeItem(at: made)
            try? fm.removeItem(at: SidebarRecord.file(for: folder))
            UserDefaults.hashbrown.removeObject(forKey: ReadRecord.key)
        }
        func settle(_ done: () -> Bool) {
            let deadline = Date().addingTimeInterval(5)
            while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        trees.hold(folder)
        settle { trees.trees[folder]?.files.count == 2 }
        ReadRecord.mark(a)
        ReadRecord.mark(b)
        finishQueuedWork()
        expect(trees.unread.isEmpty, "files just read have no mark", "\(trees.unread)")
        // a.md was read two minutes ago, and another app rewrites it now.
        var dates = ReadRecord.dates()
        dates[a.path] = Date().addingTimeInterval(-120).timeIntervalSince1970
        UserDefaults.hashbrown.set(dates, forKey: ReadRecord.key)
        try? Data("# Report\n\nMore.\n".utf8).write(to: a)
        trees.scan(folder)
        settle { !trees.unread.isEmpty }
        expect(trees.unread == [a.path], "a file changed since it was read is marked, and only that one",
               "unread \(trees.unread), stored \(String(describing: ReadRecord.dates()[a.path])), expected \(String(describing: dates[a.path]))")
        ReadRecord.mark(a)
        settle { trees.unread.isEmpty }
        expect(trees.unread.isEmpty, "reading it again takes the mark off", "\(trees.unread)")
    }

    /// B7.5: footnotes on the page: the labels shown raised in place of `[^1]`, a reference goes to its definition,
    /// and the file is saved as written, typing beside a label included.
    static func checkFootnotes() {
        let source = "A claim[^1] here.\n\n[^1]: The first source.\n\nLast line.\n"
        var page = Page(source)
        let text = page.view.string
        expect(!text.contains("[^1]") && text.contains("A claim1 here.") && text.contains("1 The first source."),
               "the page shows each footnote's label in place of its brackets", text)
        if let storage = page.view.textStorage, case let found = (text as NSString).range(of: "claim1"), found.location != NSNotFound {
            let at = found.location + 5
            let offset = storage.attribute(.baselineOffset, at: at, effectiveRange: nil) as? CGFloat ?? 0
            expect(offset > 0 && storage.attribute(HBKey.footnote, at: at, effectiveRange: nil) != nil, "raised, as a footnote", "\(offset)")
        }
        expect(page.controller.open("footnote:1") && !page.controller.revealFootnote("2", definition: true),
               "a reference goes to its definition, and one with no definition goes nowhere")
        page.type("X", after: "Last line")
        expectSaved(page, source.replacingOccurrences(of: "Last line.", with: "Last lineX."), "an edit elsewhere saves the footnotes as written")
        page = Page(source)
        page.type("!", after: "claim1")
        expectSaved(page, source.replacingOccurrences(of: "claim[^1]", with: "claim[^1]!"), "a word typed right after a label is a word after the footnote")
        // A definition of one word looks like a link's (`[^n]: Thanks.`), and is still the footnote's.
        let short = "See this[^n].\n\n[^n]: Thanks.\n"
        page = Page(short)
        expect(page.controller.open("footnote:n"), "a footnote whose definition is one word goes to it")
        page.type("!", after: "Thanks")
        expectSaved(page, "See this[^n].\n\n[^n]: Thanks!.\n", "and typing beside that definition saves it as written")
    }

    /// M5: reference-style links on the page: a reference's words in place of `[text][label]`, going where its
    /// definition says; the definitions as written; and the file saved as written, typing in a reference, beside
    /// one and in a definition included.
    static func checkReferenceLinks() {
        let source = "See [the docs][docs] and [Sparkle] here.\n\n[docs]: https://example.com/docs\n[sparkle]: https://sparkle-project.org\n"
        var page = Page(source)
        let text = page.view.string
        expect(text.contains("See the docs and Sparkle here.") && text.contains("[docs]: https://example.com/docs"),
               "the page shows a reference's words, and the definitions as written", text)
        let found = (text as NSString).range(of: "the docs")
        let link = found.location == NSNotFound ? nil : page.view.textStorage?.attribute(.link, at: found.location, effectiveRange: nil)
        expect(link as? String == "https://example.com/docs", "going where its definition says", "\(String(describing: link))")
        page.type("X", after: "See the doc")
        expectSaved(page, source.replacingOccurrences(of: "[the docs][docs]", with: "[the docXs][docs]"), "a word typed in a reference keeps it a reference")
        page = Page(source)
        page.type("!", after: "here")
        expectSaved(page, source.replacingOccurrences(of: "here.", with: "here!."), "an edit beside references saves them as written")
        page = Page(source)
        page.type("/v2", after: "https://example.com/docs")
        expectSaved(page, source.replacingOccurrences(of: "example.com/docs\n", with: "example.com/docs/v2\n"), "a definition is saved as it's typed")
        // Sol's review, 1: a linked badge (a picture by reference inside a link by reference) and a picture by
        // reference alone keep their Markdown when a key is pressed beside them.
        let badges = "See [![CI][badge]][project] and ![logo][badge].\n\n[badge]: https://example.com/badge.svg\n[project]: https://example.com\n"
        page = Page(badges)
        page.type("!", after: "See")
        expectSaved(page, badges.replacingOccurrences(of: "See [", with: "See! ["), "typing beside a linked badge saves the badge as written")
        // Sol's review, 2: links by reference side by side, with the same label, stay apart, and one with no words stays.
        let adjacent = "See [red][x][blue][x], [red][x] [blue][x] and [][x].\n\n[x]: https://example.com\n"
        page = Page(adjacent)
        page.type("!", after: "See")
        expectSaved(page, adjacent.replacingOccurrences(of: "See [", with: "See! ["), "typing beside links by reference side by side keeps each, and an empty one")
        // Sol's review, 3: a definition in a list item, one with its address in angle brackets, and one over a
        // setext heading are read; one with its address on the next line isn't, and its link is kept as written.
        for (source, place) in [("See [docs][x].\n\n- [x]: https://example.com/a\n", "in a list item"),
                                ("See [docs][x].\n\n[x]: <local file.md>\n", "in angle brackets with a space"),
                                ("See [docs][x].\n\n[x]: https://example.com/c\nTitle\n=====\n", "over a setext heading"),
                                ("See [docs][x].\n\n[x]:\n  https://example.com/b\n", "with its address on the next line")] {
            page = Page(source)
            page.type("!", after: "See")
            expectSaved(page, source.replacingOccurrences(of: "See [", with: "See! ["), "typing beside a link by reference defined \(place) saves it as written")
        }
        page = Page("See [docs][x].\n\n- [x]: https://example.com/a\n")
        let listed = (page.view.string as NSString).range(of: "docs")
        expect(listed.location != NSNotFound && page.view.textStorage?.attribute(.link, at: listed.location, effectiveRange: nil) as? String == "https://example.com/a",
               "and a definition in a list item is where its link goes")
        // Sol's review, 5: new words in `[docs]` or `[Docs][]` keep the label they were found by, and a definition's
        // new address is where its links go, on the page at once and after Read mode rebuilds it.
        let byWords = "See [docs] and [Docs][].\n\n[docs]: https://example.com/old\n"
        page = Page(byWords)
        page.type("X", after: "See doc")
        page.type("Y", after: "and Do")
        expectSaved(page, "See [docXs][docs] and [DoYcs][Docs].\n\n[docs]: https://example.com/old\n", "new words in a link found by its words keep its label")
        page = Page(byWords)
        page.type("/new", after: "example.com/old")
        expectSaved(page, byWords.replacingOccurrences(of: "/old\n", with: "/old/new\n"), "a definition's new address is saved as typed")
        func goes(_ words: String) -> String? {
            let range = (page.view.string as NSString).range(of: words)
            return range.location == NSNotFound ? nil : page.view.textStorage?.attribute(.link, at: range.location, effectiveRange: nil) as? String
        }
        expect(goes("docs") == "https://example.com/old/new" && goes("Docs") == "https://example.com/old/new", "and its links go to the new address at once")
        page.controller.setEditing(false)
        expect(goes("docs") == "https://example.com/old/new" && goes("Docs") == "https://example.com/old/new", "and still after Read mode")
        // Sol's re-check: Sol's fixtures, with `!` typed after "See": a shortcut written with underscores, one whose
        // definition has its address on the next line, brackets and a code span inside a reference's words, and a
        // reference and a link whose words go over a line. Each is saved exactly as written.
        for source in ["See [_docs_].\n\n[_docs_]: https://example.com/old\n",
                       "See [x].\n\n[x]:\n  https://example.com/old\n",
                       "See [red [blue]][x] and [using `]`][x].\n\n[x]: https://example.com/old\n",
                       "See [two\nwords][x] and [more\nwords](#more).\n\n[x]: https://example.com/old\n"] {
            page = Page(source)
            page.type("!", after: "See")
            expectSaved(page, source.replacingOccurrences(of: "See", with: "See!"), "typing beside \(source.split(separator: "\n")[0]) saves it as written")
        }
        page = Page("See [_docs_].\n\n[_docs_]: https://example.com/old\n")
        expect(goes("docs") == "https://example.com/old", "a shortcut written with underscores is a link")
        page.type("X", after: "See do")
        expectSaved(page, "See [*doXcs*][_docs_].\n\n[_docs_]: https://example.com/old\n", "and new words in it keep its label as written")
        page = Page("See [using `]`][x].\n\n[x]: https://example.com/old\n")
        expect(goes("using") == "https://example.com/old", "a `]` in a code span doesn't end a link's words")
        // Sol's re-check: a reference pasted inside a code span is code's text, as the text view pastes it.
        page = Page("See `copy here`.\n\n[x]: https://example.com/old\n")
        page.view.setSelectedRange(NSRange(location: NSMaxRange((page.view.string as NSString).range(of: "copy ")), length: 0))
        let board = NSPasteboard.withUniqueName()
        board.setString("[docs][x]", forType: .string)
        expect(!page.controller.paste("[docs][x]") && page.view.readSelection(from: board, type: .string), "a reference pasted in code is left to the text view")
        expectSaved(page, "See `copy [docs][x]here`.\n\n[x]: https://example.com/old\n", "and saved as code")
        board.releaseGlobally()
        // Sol's second re-check: nested brackets that name nothing, 26 pairs (Sol's 71-byte file) and 100, open and
        // take an edit in well under a second, and are saved as written.
        for pairs in [26, 100] {
            let source = "Literal example " + String(repeating: "[", count: pairs) + "x" + String(repeating: "]", count: pairs) + ".\n"
            let started = Date()
            page = Page(source)
            page.type("!", after: "example")
            let seconds = Date().timeIntervalSince(started)
            expect(seconds < 1, "\(pairs) nested brackets open and take an edit in under a second", String(format: "%.2fs", seconds))
            expectSaved(page, source.replacingOccurrences(of: "example", with: "example!"), "and are saved as written")
        }
    }

    /// B7.4: a file another app rewrites says so, with how many places changed, and one Git doesn't track marks
    /// those places against what it held before.
    static func checkReloadSaysWhatChanged() {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("hashbrown-reload-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent("notes.md")
        let old = "# Notes\n\nOne.\n\nTwo.\n\nThree.\n"
        let new = "# Notes\n\nOne.\n\nTwo, changed.\n\nThree.\n\nFour.\n"
        try? Data(old.utf8).write(to: file)
        let page = PageController()
        page.load(text: old, filename: "notes.md", url: file)
        func settle(until done: () -> Bool) {
            let deadline = Date().addingTimeInterval(5)
            while !done(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        // The first read of Git, which finds no repository.
        finishQueuedWork()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        expect(!page.tracked && page.changeCount == 0, "a file Git doesn't track has no change marks", "\(page.changeCount)")
        // Another app writes the file; the window reloads it, as `FileWatch` does.
        try? Data(new.utf8).write(to: file)
        page.load(text: new, filename: "notes.md", url: file)
        page.reloadedFromDisk(previous: old)
        settle { page.changeCount == 2 }
        expect(page.reloadNotice == 2, "the page says it was updated, with the two places that changed", "\(String(describing: page.reloadNotice))")
        expect(page.changeCount == 2 && page.changes.values.sorted { "\($0)" < "\($1)" }.map { "\($0)" } == ["added", "modified"],
               "and marks them against what the file held before: one changed paragraph, one new", "\(page.changeCount) \(page.changes.values.map { "\($0)" })")
        // The count is of places as Compare shows them: a reworded item whose blank line moved from under it to over
        // it is one place, though the file's lines give two runs. Only a short run is matched for the count (a
        // reload matched every run, and held the window for it), so a long one is counted as its lines stand.
        func places(_ before: String, _ after: String) -> Int? {
            let page = PageController()
            page.load(text: after, filename: "list.md", url: nil)
            page.reloadedFromDisk(previous: before)
            return page.reloadNotice
        }
        func items(_ count: Int, _ month: String) -> String { (0..<count).map { "- Order \($0) ships in \(month).\n" }.joined() }
        let one = places("- Orders are confirmed by email.\n- The service opens in October.\n\n- Tracking shows delivery dates.\n",
                         "- Orders are confirmed by email.\n\n- The service opens in November.\n- Tracking shows delivery dates.\n")
        expect(one == 1, "a reworded item whose blank line moved across it is one change", "\(String(describing: one))")
        let long = places("- First.\n" + items(30, "October") + "\n- Last.\n", "- First.\n\n" + items(30, "November") + "- Last.\n")
        expect(long == 2, "30 reworded items aren't matched for the count: their lines stand as two runs", "\(String(describing: long))")
    }

    /// B7.3: Copy as Markdown and Copy Location, for handing a passage to a coding agent.
    static func checkCopyLocation() {
        let source = "# Top\n\nIntro with **bold** and a [link](x.md).\n\n## Set up\n\n- one\n- two\n\nEnd.\n"
        let page = Page(source)
        let folder = URL(fileURLWithPath: "/tmp/hashbrown-copy-check")
        page.controller.fileURL = folder.appendingPathComponent("docs/notes.md")
        page.controller.workspaceFolders = [folder]
        func select(_ from: String, through to: String) {
            let text = page.view.string as NSString
            let start = text.range(of: from).location, end = NSMaxRange(text.range(of: to))
            page.view.setSelectedRange(NSRange(location: start, length: end - start))
        }
        select("bold", through: "link")
        expect(page.controller.selectionMarkdown() == "**bold** and a [link](x.md)", "Copy as Markdown inside a paragraph keeps the words' styles and link",
               page.controller.selectionMarkdown() ?? "nil")
        select("Set up", through: "two")
        expect(page.controller.selectionMarkdown() == "## Set up\n\n- one\n- two", "across blocks it copies them as the file has them",
               page.controller.selectionMarkdown() ?? "nil")
        select("one", through: "two")
        expect(page.controller.selectionLocation() == "docs/notes.md:7-8 — Set up", "Copy Location gives the path in the sidebar folder, the lines and the section",
               page.controller.selectionLocation() ?? "nil")
        page.view.setSelectedRange(NSRange(location: (page.view.string as NSString).range(of: "Intro").location, length: 0))
        expect(page.controller.selectionLocation() == "docs/notes.md:3 — Top", "with nothing selected, the caret's line", page.controller.selectionLocation() ?? "nil")
        page.controller.workspaceFolders = []
        expect(page.controller.selectionLocation() == "/tmp/hashbrown-copy-check/docs/notes.md:3 — Top", "and the whole path when no sidebar folder holds the file",
               page.controller.selectionLocation() ?? "nil")
        let board = NSPasteboard(name: NSPasteboard.Name("hashbrown-checks-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        expect(page.controller.copy(page.controller.selectionLocation(), to: board) && board.string(forType: .string)?.hasSuffix("notes.md:3 — Top") == true,
               "and it goes on the clipboard")
        expect(page.saved.isEmpty, "copying never changes the document")
    }

    static func checkCommandClickPaths() {
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent("reports-\(UUID())", isDirectory: true)
        let folder = root.appendingPathComponent("notes", isDirectory: true)
        let review = folder.appendingPathComponent("Review.md")
        let pdf = root.appendingPathComponent("June #1.pdf")
        let swift = root.appendingPathComponent("Main.swift")
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for file in [review, pdf, swift] { try? Data().write(to: file) }
        // A copied document can have execute permission without being an executable.
        for file in [review, pdf] { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path) }
        expect([review, pdf].allSatisfy { fm.isExecutableFile(atPath: $0.path) }, "the Markdown and PDF fixtures have execute permission")
        let scripts = ["build.sh", "run.command", "profile.terminal", "configure"]
        for name in scripts { try? Data().write(to: folder.appendingPathComponent(name)) }
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.appendingPathComponent("configure").path)
        try? fm.createSymbolicLink(at: folder.appendingPathComponent("alias.txt"), withDestinationURL: folder.appendingPathComponent("build.sh"))
        try? fm.createSymbolicLink(at: folder.appendingPathComponent("alias.command"), withDestinationURL: swift)
        let revealOnly = scripts + ["alias.txt", "alias.command"]
        let projectNote = root.appendingPathComponent("docs/Summary.md")
        try? fm.createDirectory(at: projectNote.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data().write(to: projectNote)
        try? Data().write(to: root.appendingPathComponent("Review.md"))
        let page = Page("")
        let window = NSWindow(contentRect: page.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        let source = """
        - Read `\(review.path)`.
        - Also (./Review.md), `../June #1.pdf` and Review.md.
        - [Review.md](else.md) missing.md notes/ ~/\(root.lastPathComponent)/notes/Review.md
        - See <!--c:abcdef-->Review<!--/c:abcdef-->.md or Review.md<br>next
        - Review.md:120 and Review.md#L7 and `../Main.swift:20`
        - \(revealOnly.joined(separator: " ")) docs/Summary.md:3 ./docs/Summary.md
        """
        page.controller.load(text: source, filename: "brief.md", url: folder.appendingPathComponent("brief.md"))
        page.controller.setEditing(false)
        var handed: [URL] = [], tabs: [URL] = []
        page.controller.handOff = { handed.append($0) }
        var revealed: [URL] = []
        page.controller.revealFile = { revealed.append($0) }
        page.controller.openFile = { url, anchor, newTab in
            if newTab && anchor == nil { tabs.append(url) }
        }
        func pointer(_ words: String, command: Bool) -> NSCursor {
            let index = (page.view.string as NSString).range(of: words).location
            let rect = window.convertFromScreen(page.view.screenRect(forCharacter: index))
            let point = page.view.convert(NSPoint(x: rect.midX, y: rect.midY), from: nil)
            page.view.updatePointer(at: point, command: command)
            return NSCursor.current
        }
        expect(pointer("Read", command: false) == .arrow && pointer("./Review", command: false) == .arrow
               && pointer("./Review", command: true) == .pointingHand && pointer("./Review", command: false) == .arrow
               && pointer("missing.md", command: true) == .arrow && pointer("Review.md missing", command: false) == .pointingHand,
               "reading uses the arrow, links use a hand, and Command shows a hand only over existing paths")
        func click(_ view: NSView, _ screenRect: NSRect) {
            let rect = window.convertFromScreen(screenRect)
            let point = NSPoint(x: rect.midX, y: rect.midY)
            let down = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: .command, timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            view.mouseDown(with: down)
        }
        func click(_ words: String, offset: Int = 0) {
            let index = (page.view.string as NSString).range(of: words).location + offset
            click(page.view, page.view.screenRect(forCharacter: index))
        }
        click("notes/Review.md", offset: 10)
        click("./Review.md", offset: 3)
        click("June #1.pdf")
        click("~/reports")
        page.controller.setEditing(true)
        expect(pointer("Read", command: false) == .iBeam && pointer("June", command: true) == .pointingHand,
               "Edit keeps its I-beam and shows the hand for Command over a file")
        click("and Review.md.", offset: 12)
        expect(tabs.map(\.path) == Array(repeating: review.path, count: 4) && handed.map(\.path) == [pdf.path] && page.saved.isEmpty,
               "Command-click opens Markdown in a new tab and other files in their default app", "\(tabs) \(handed)")
        page.controller.setEditing(false)
        tabs = []
        var anchors: [Anchor?] = []
        page.controller.openFile = { url, anchor, newTab in
            if newTab { tabs.append(url); anchors.append(anchor) }
        }
        for words in ["Review<!--", "Review.md<br>", "Review.md:120", "Review.md#L7", "Main.swift:20"] {
            let active = pointer(words, command: true) == .pointingHand
            expect(active, "Command hover recognizes \(words)")
            if active { click(words) }
        }
        expect(tabs.map(\.path) == Array(repeating: review.path, count: 4) && anchors == [nil, nil, .line(120), .line(7)],
               "Command-click reads the visible path and opens the requested line in a new tab")
        expect(handed.map(\.path) == [pdf.path, swift.path], "other apps receive the file without the line suffix")
        for script in revealOnly { click(script) }
        expect(revealed.map(\.lastPathComponent) == revealOnly && handed.count == 2,
               "Command-click reveals scripts, terminal profiles, executables and symlinks to scripts without opening them")
        expect(pointer("docs/Summary.md:3", command: true) == .arrow, "a missing project path stays text without a Git root")
        page.controller.repoRoot = root
        let projectHit = pointer("docs/Summary.md:3", command: true) == .pointingHand
        expect(projectHit, "Command hover finds a relative path after the Git root becomes available")
        if projectHit { click("docs/Summary.md:3") }
        expect(tabs.last?.path == projectNote.path && anchors.last == .some(.line(3)),
               "a project path in a nested note opens at its line from the Git root")
        click("and Review.md.", offset: 6)
        expect(tabs.last?.path == review.path && pointer("./docs/Summary.md", command: true) == .arrow,
               "the note's own file wins and explicit ./ paths stay relative to the note")
        let storage = page.view.textStorage!
        func path(_ words: String) -> Links.FilePath? {
            Links.FilePath(storage, at: (storage.string as NSString).range(of: words).location, in: page.view)
        }
        let literal = folder.appendingPathComponent("Review.md#L7")
        try? Data().write(to: literal)
        let exact = path("Review.md#L7")?.file(relativeTo: folder)
        expect(exact?.url.path == literal.path && exact?.anchor == nil, "a literal filename wins over a line suffix")
        expect(path("Review.md missing") == nil && path("),") == nil, "explicit links and adjacent punctuation keep their own clicks")
        expect(path("missing.md")?.file(relativeTo: folder) == nil && path("notes/ ~")?.file(relativeTo: root) == nil
               && path("./Review.md")?.file(relativeTo: nil) == nil, "missing files, folders and relative paths without a base stay text")
        let field = LinkField(labelWithString: "")
        field.frame = NSRect(x: 0, y: 0, width: 200, height: 30)
        field.showLinks(NSAttributedString(string: "Review.md"))
        field.openLink = { [weak controller = page.controller] in controller?.open($0) ?? false }
        page.view.addSubview(field)
        tabs = []
        click(field, field.screenRect(for: NSRange(location: 2, length: 1)))
        expect(tabs.map(\.path) == [review.path], "a table or callout field opens Markdown in a new tab")
        revealed = []
        handed = []
        for link in ["run.command", "build.sh:3", "configure", "../Main.swift"] { page.controller.open(link) }
        expect(revealed.map(\.lastPathComponent) == ["run.command", "build.sh", "configure"] && handed.map(\.path) == [swift.path],
               "a written link to a script reveals it in Finder, and other files still go to their apps", "\(revealed) \(handed)")
    }

    /// B7.2: a link to a line opens that Markdown file there (`other.md:5`, `other.md#L2`), or scrolls this page
    /// to it (`#L47`); a web address with a port is still a web address.
    static func checkLinksToALine() {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("hashbrown-line-links-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let other = folder.appendingPathComponent("other.md")
        try? Data("# Other\n\nOne.\n\nTwo.\n".utf8).write(to: other)
        let page = PageController()
        let shown = hosted(PageRepresentable(page: page).frame(width: 600, height: 400), dark: false)
        page.load(text: "# Top\n\n" + (1...60).map { "- item \($0)" }.joined(separator: "\n") + "\n", filename: "list.md", url: folder.appendingPathComponent("list.md"))
        finishQueuedWork()
        var opened: [(URL, Anchor?)] = []
        page.openFile = { url, anchor, _ in opened.append((url, anchor)) }
        let handled = ["other.md:5", "other.md#L2", "other.md#L2-L4"].map { page.open($0) }
        expect(handled == [true, true, true] && opened.map(\.0) == [other, other, other] && opened.map(\.1) == [.line(5), .line(2), .line(2)],
               "a link to a line of another Markdown file opens it at that line", "\(opened)")
        opened = []
        page.open("other.md#one")
        expect(opened.map(\.1) == [.heading("one")], "and a link to a section still opens it at the section", "\(opened)")
        // Another kind of file goes to its own app, as the file: the app can't be told the line.
        let tool = folder.appendingPathComponent("tool.swift")
        try? Data("let a = 1\n".utf8).write(to: tool)
        var handed: [URL] = []
        page.handOff = { handed.append($0) }
        opened = []
        expect(page.open("tool.swift:1") && handed.map(\.standardizedFileURL) == [tool.standardizedFileURL] && opened.isEmpty,
               "a line of a file that isn't Markdown hands over the file, without its line", "\(handed)")
        var missing: [URL] = []
        page.sayMissing = { missing.append($0) }
        handed = []
        expect(page.open("gone.md") && page.open("gone.pdf") && missing.map(\.lastPathComponent) == ["gone.md", "gone.pdf"] && handed.isEmpty,
               "a link to a file that isn't there says so, and is handed to nothing", "\(missing) \(handed)")
        expect(page.open("https://example.com/gone.md") && missing.count == 2 && handed.count == 1, "a web address is still handed over")
        guard let text = page.textView else { return expect(false, "the page for the line links has its text view") }
        let before = text.visibleRect.minY
        expect(page.open("#L47") && text.visibleRect.minY > before + 100, "#L47 scrolls this page to its line",
               "from \(before) to \(text.visibleRect.minY)")
        expect(Links.resolve("https://example.com:8080/a", base: folder)?.port == 8080 && LinkCheck.lineTarget("https://example.com:8080") == nil,
               "a web address with a port isn't a line")
        _ = shown.window
    }

    static func checkSearchInFiles() {
        let fm = FileManager.default
        let made = fm.temporaryDirectory.appendingPathComponent("hashbrown-search-files-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: made.appendingPathComponent("notes"), withIntermediateDirectories: true)
        let folder = made.resolvingSymlinksInPath()
        try? Data("# Alpha\n\nThe needle is here.\n\nOther words.\n\nNeedle again.\n".utf8).write(to: folder.appendingPathComponent("alpha.md"))
        try? Data("# Beta\n\nNothing to find.\n".utf8).write(to: folder.appendingPathComponent("beta.md"))
        try? Data("A needle in a folder.\n".utf8).write(to: folder.appendingPathComponent("notes/gamma.md"))
        defer {
            FolderTrees.shared.forget(folder)
            try? fm.removeItem(at: made)
            try? fm.removeItem(at: SidebarRecord.file(for: folder))
            UserDefaults.hashbrown.removeObject(forKey: SidebarSearch.inFiles)
        }
        UserDefaults.hashbrown.set(true, forKey: SidebarSearch.inFiles)
        let state = SidebarJumpState(folder: folder, current: folder.appendingPathComponent("beta.md"))
        let hosting = NSHostingView(rootView: SidebarJumpView(state: state))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 280, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        defer { window.contentView = nil }
        func table(in view: NSView) -> NSTableView? {
            (view as? NSTableView) ?? view.subviews.lazy.compactMap(table).first
        }
        func rows(when done: (Int) -> Bool) -> Int {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                hosting.layoutSubtreeIfNeeded()
                if let count = table(in: hosting)?.numberOfRows, done(count) { return count }
            }
            return table(in: hosting)?.numberOfRows ?? -1
        }
        let deadline = Date().addingTimeInterval(10)
        while FolderTrees.shared.trees[folder]?.files.count != 3 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        state.query = "needle"
        // Two files hold it: their names as section titles, then their lines (two in alpha.md, one in gamma.md).
        let found = rows { $0 == 5 }
        expect(found == 5, "Search in Files lists the three lines holding the words under their two files, closed folders' too", "\(found) rows")
        UserDefaults.hashbrown.set(false, forKey: SidebarSearch.inFiles)
        let named = rows { $0 == 0 }
        expect(named == 0, "searching names again finds no file named so", "\(named) rows")

        // A line opens the page there: a list item deep in one long list lands on itself, not the list's start.
        let source = "# Top\n\n" + (1...60).map { "- item \($0)" }.joined(separator: "\n") + "\n\nAfter.\n"
        let page = PageController()
        let shown = hosted(PageRepresentable(page: page).frame(width: 600, height: 400), dark: false)
        page.load(text: source, filename: "list.md", url: nil)
        finishQueuedWork()
        guard let text = page.textView, let layout = text.layoutManager, let container = text.textContainer else {
            return expect(false, "the page for the line check has its text view")
        }
        layout.ensureLayout(for: container)
        func onScreen(_ words: String) -> Bool {
            let range = (text.string as NSString).range(of: words)
            guard range.location != NSNotFound else { return false }
            let rect = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)
                .offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
            return NSIntersectsRect(rect, text.visibleRect)
        }
        page.scrollToLine(47)  // "- item 45": the heading, a blank line, then the items from line 3.
        expect(onScreen("item 45") && !onScreen("item 1\n"), "a line of a long list scrolls to that item",
               "visible \(text.visibleRect)")
        page.scrollToLine(1)
        expect(onScreen("Top") && !onScreen("item 45"), "and line 1 back to the top", "visible \(text.visibleRect)")
        _ = shown.window
    }

    static func checkSidebarKeepsFileScrollOnSelection() {
        let fm = FileManager.default
        let made = fm.temporaryDirectory.appendingPathComponent("hashbrown-sidebar-scroll-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: made, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: made) }
        let folder = made.resolvingSymlinksInPath()
        for index in 1...80 {
            try? Data("# File \(index)\n".utf8).write(to: folder.appendingPathComponent(String(format: "file-%03d.md", index)))
        }
        defer {
            FolderTrees.shared.forget(folder)
            try? fm.removeItem(at: SidebarRecord.file(for: folder))
        }
        let first = folder.appendingPathComponent("file-001.md")
        let picked = folder.appendingPathComponent("file-070.md")
        let state = SidebarJumpState(folder: folder, current: first)
        let headings = (1...30).map { "## Section \($0)\n\nWords.\n" }.joined(separator: "\n")
        state.page.load(text: headings, filename: "check.md", url: nil)
        let hosting = NSHostingView(rootView: SidebarJumpView(state: state))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 280, height: 640),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        let deadline = Date().addingTimeInterval(10)
        while FolderTrees.shared.trees[folder]?.files.count != 80 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        hosting.layoutSubtreeIfNeeded()
        func scrollViews(in view: NSView) -> [NSScrollView] {
            var found: [NSScrollView] = []
            if let scroll = view as? NSScrollView { found.append(scroll) }
            for child in view.subviews { found += scrollViews(in: child) }
            return found
        }
        func fileList() -> NSScrollView? {
            hosting.layoutSubtreeIfNeeded()
            return scrollViews(in: hosting).first {
                $0.contentView.bounds.height > 250 && ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height + 500
            }
        }
        guard let list = fileList(), let document = list.documentView else {
            return expect(false, "a long file list and expanded outline share the offscreen sidebar")
        }
        let low = max(0, document.bounds.maxY - list.contentView.bounds.height - 50)
        list.contentView.scroll(to: NSPoint(x: 0, y: low))
        list.reflectScrolledClipView(list.contentView)
        finishQueuedWork()
        let before = list.contentView.bounds.minY
        expect(before > 500, "the sidebar file list can scroll near its bottom with Outline expanded", "offset \(before)")
        let carried = SidebarScroll.offset(in: window)
        expect(carried == before, "the sidebar carries the file list's scroll offset into the next document window")
        state.current = picked
        state.generation += 1
        state.page.load(text: headings.replacingOccurrences(of: "Section", with: "Other section"), filename: "check.md", url: nil)
        DispatchQueue.main.async { SidebarScroll.restore(carried, in: window) }
        finishQueuedWork()
        guard let afterList = fileList() else { return expect(false, "the selected file keeps a file list") }
        let after = afterList.contentView.bounds.minY
        expect(abs(after - before) < 8, "selecting a file keeps the sidebar file list's scroll position",
               "before \(before), after \(after)")
        _ = window
    }

    /// The same in the window the owner uses: a document window, its page beside the sidebar and scrolled too.
    /// A file opened in a new tab is a new window (`SidebarOpen.open`), which takes the old one's file list
    /// offset, and so does a tab that comes to the front (`WindowTabs.join`).
    /// The page has a scroll view of its own, and the Outline another: only the file list's offset may travel.
    static func checkSidebarScrollInDocumentWindow() {
        let fm = FileManager.default
        let made = fm.temporaryDirectory.appendingPathComponent("hashbrown-split-scroll-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: made, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: made) }
        let folder = made.resolvingSymlinksInPath()
        let page = (1...60).map { "## Section \($0)\n\nWords about section \($0).\n" }.joined(separator: "\n")
        for index in 1...80 { try? Data(page.utf8).write(to: folder.appendingPathComponent(String(format: "report-%03d.md", index))) }
        defer {
            FolderTrees.shared.forget(folder)
            try? fm.removeItem(at: SidebarRecord.file(for: folder))
        }
        var workspace = Workspace()
        workspace.folders = [folder]
        workspace.expanded = [folder]
        func open(_ url: URL) -> NSWindow {
            SidebarOpen.handoff[url] = WindowTabs.Sidebar(shown: true, workspace: workspace)
            let hosting = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: page)), fileURL: url))
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 1000, height: 640),
                                  styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            let deadline = Date().addingTimeInterval(10)
            while (FolderTrees.shared.trees[folder]?.files.count != 80 || fileList(in: window) == nil) && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                window.layoutIfNeeded()
            }
            finishQueuedWork()
            return window
        }
        func scrollViews(in view: NSView?) -> [NSScrollView] {
            guard let view else { return [] }
            return (view as? NSScrollView).map { [$0] } ?? [] + view.subviews.flatMap(scrollViews)
        }
        func pageScroll(in window: NSWindow) -> NSScrollView? { scrollViews(in: window.contentView).first { $0.documentView is HBTextView } }
        // The tall list that isn't the page: the files. (The Outline's is short at its default height.)
        func fileList(in window: NSWindow) -> NSScrollView? {
            window.layoutIfNeeded()
            return scrollViews(in: window.contentView).first {
                !($0.documentView is HBTextView) && $0.contentView.bounds.height > 250 && ($0.documentView?.bounds.height ?? 0) > $0.contentView.bounds.height + 500
            }
        }
        let first = open(folder.appendingPathComponent("report-001.md"))
        guard let list = fileList(in: first), let files = list.documentView, let text = pageScroll(in: first) else {
            return expect(false, "a document window shows its long file list beside a page with a scroll view of its own",
                          "\(scrollViews(in: first.contentView).map { "\($0.documentView.map { String(describing: type(of: $0)) } ?? "none") \($0.contentView.bounds.height) of \($0.documentView?.bounds.height ?? 0)" })")
        }
        text.contentView.scroll(to: NSPoint(x: 0, y: 900))
        text.reflectScrolledClipView(text.contentView)
        let low = max(0, files.bounds.maxY - list.contentView.bounds.height - 50)
        list.contentView.scroll(to: NSPoint(x: 0, y: low))
        list.reflectScrolledClipView(list.contentView)
        finishQueuedWork()
        let before = list.contentView.bounds.minY
        let carried = SidebarScroll.offset(in: first)
        expect(before > 500 && carried == before, "a pick carries the file list's offset, not the page's",
               "file list \(before), page \(text.contentView.bounds.minY), carried \(String(describing: carried))")

        let next = open(folder.appendingPathComponent("report-078.md"))
        DispatchQueue.main.async { SidebarScroll.restore(carried, in: next) }
        finishQueuedWork()
        let after = fileList(in: next)?.contentView.bounds.minY ?? -1
        let nextPage = pageScroll(in: next)?.contentView.bounds.minY ?? -1
        expect(abs(after - before) < 8 && nextPage < 1, "the next window's file list opens where the last one was, and its page at the top",
               "before \(before), after \(after), page \(nextPage)")
        for window in [first, next] {
            window.contentView = nil
            window.close()
        }
    }

    /// A narrow page (Fable F23, Astra F9): its margins shrink with it, so a 240-point page keeps most of its width for
    /// text; in an 820-point window with the sidebar open, Markdown Beside the Page hides the sidebar rather than leave
    /// the page a sliver; and the page stays where it was read, not back at the top.
    static func checkNarrowPage() {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("hashbrown-narrow-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = (1...60).map { "## Section \($0)\n\nWords about section \($0).\n" }.joined(separator: "\n")
        let file = folder.appendingPathComponent("report.md")
        try? Data(text.utf8).write(to: file)
        defer {
            FolderTrees.shared.forget(folder)
            try? fm.removeItem(at: SidebarRecord.file(for: folder))
            try? fm.removeItem(at: folder)
        }
        var workspace = Workspace()
        workspace.folders = [folder]
        SidebarOpen.handoff[file] = WindowTabs.Sidebar(shown: true, workspace: workspace)
        let hosting = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: text)), fileURL: file))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 820, height: 640),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer {
            window.contentView = nil
            window.close()
        }
        func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
            guard let view else { return [] }
            return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
        }
        func settle(until done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.05)); window.layoutIfNeeded() } while !done() && Date() < end
            finishQueuedWork()
        }
        func pageScroll() -> NSScrollView? { views(NSScrollView.self, in: window.contentView).first { $0.documentView is HBTextView } }
        func sidebarShown() -> Bool { views(NSOutlineView.self, in: window.contentView).contains { $0.window != nil && $0.visibleRect.width > 0 } }
        settle { pageScroll() != nil && sidebarShown() }
        guard let first = pageScroll(), let page = (first.documentView as? HBTextView)?.page else {
            return expect(false, "a document window opens with its page and sidebar")
        }
        // The window's own page, as the app sets it up, made narrow and given back its width.
        if let view = first.documentView as? HBTextView {
            let width = view.frame.width
            view.setFrameSize(NSSize(width: 240, height: view.frame.height))
            let column = view.textContainer?.size.width ?? 0
            expect(column >= 200 && view.textContainerOrigin.x <= 20, "a 240-point page keeps most of its width for text",
                   "column \(column) at \(view.textContainerOrigin.x)")
            view.setFrameSize(NSSize(width: width, height: view.frame.height))
        }
        first.contentView.scroll(to: NSPoint(x: 0, y: 1200))
        first.reflectScrolledClipView(first.contentView)
        settle { true }
        let reading = page.currentHeading
        page.toggleSource()
        settle { pageScroll().map { $0.contentView.bounds.minY > 0 } == true && !sidebarShown() }
        let now = pageScroll()
        expect(!sidebarShown(), "Markdown Beside the Page in an 820-point window hides the sidebar, not the page")
        // With folders in the sidebar the Markdown took all but 100 points of the window.
        func markdownWidth() -> CGFloat { views(SourceTextView.self, in: window.contentView).first?.enclosingScrollView?.frame.width ?? 0 }
        let markdown = markdownWidth()
        expect(markdown > 0 && abs(markdown - (now?.frame.width ?? 0)) <= 2, "and the Markdown and the page have half the window each",
               "Markdown \(markdown), page \(now?.frame.width ?? -1)")
        expect((now?.contentView.bounds.minY ?? 0) > 0 && page.currentHeading == reading,
               "and the page stays where it was read", "at \(now?.contentView.bounds.minY ?? -1), heading \(String(describing: page.currentHeading)) was \(String(describing: reading))")
        // The divider between them, dragged as the mouse drags it.
        guard let divider = views(PaneDividerView.self, in: window.contentView).first else {
            return expect(false, "the Markdown and the page have a divider between them")
        }
        func mouse(_ type: NSEvent.EventType, x: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 300), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let grabbed = divider.convert(NSPoint(x: divider.bounds.midX, y: 0), to: nil).x
        // The divider follows the drag in a loop of its own, so the rest of the drag is waiting for it.
        window.postEvent(mouse(.leftMouseDragged, x: grabbed + 100), atStart: false)
        window.postEvent(mouse(.leftMouseUp, x: grabbed + 100), atStart: false)
        divider.mouseDown(with: mouse(.leftMouseDown, x: grabbed))
        settle { abs(markdownWidth() - markdown - 100) <= 2 }
        expect(abs(markdownWidth() - markdown - 100) <= 2, "dragging the divider 100 points makes the Markdown 100 points wider",
               "\(markdownWidth()) from \(markdown)")
        page.toggleSource()
        settle { views(SourceTextView.self, in: window.contentView).isEmpty }
        page.toggleSource()
        settle { abs(markdownWidth() - markdown) <= 2 }
        expect(abs(markdownWidth() - markdown) <= 2, "and opened again, the Markdown has half the window once more", "\(markdownWidth())")
    }

    /// Hashbrown's own row of tabs reads macOS's tab group: three windows made tabs, off screen.
    static func checkTabRow() {
        let file = URL(fileURLWithPath: "/notes/old.md")
        let target = URL(fileURLWithPath: "/notes/draft.v2.md")
        expect((try? WindowTabs.renameTarget(file, typed: "draft.v2")) == target
               && (try? WindowTabs.renameTarget(file, typed: "draft.v2.md")) == target,
               "renaming a tab keeps the file extension exactly once")
        expect([" ", ".", "..", "../other", "/other"].allSatisfy { (try? WindowTabs.renameTarget(file, typed: $0)) == nil },
               "renaming cannot move a document outside its folder")
        func tab(_ title: String, selected: Bool = false) -> WindowTabs.Tab { .init(id: title.hashValue, title: title, selected: selected) }
        let three = [tab("a"), tab("b", selected: true), tab("c")]
        let five = [tab("a"), tab("b"), tab("c"), tab("d"), tab("e", selected: true)]
        expect((0..<3).map { WindowTabs.divides(after: $0, in: three) } == [false, false, false], "three tabs with the middle one open have no line between them")
        expect((0..<5).map { WindowTabs.divides(after: $0, in: five) } == [true, true, true, false, false],
               "five tabs with the last one open have a line between the others, and none beside the open one")
        expect(WindowTabs.landing(from: 0, dragged: 260, step: 100, count: 3) == 2 && WindowTabs.landing(from: 2, dragged: -40, step: 100, count: 3) == 2
               && WindowTabs.landing(from: 1, dragged: -900, step: 100, count: 3) == 0, "a dragged tab lands at the nearest place in the row, never past its ends")
        expect(!WindowTabs.leaves(40, letGo: false) && WindowTabs.leaves(40, letGo: true) && WindowTabs.leaves(90, letGo: false) && !WindowTabs.leaves(10, letGo: true),
               "a lifted tab is a pill near the row, its window further off or once let go, and a tab again let go back on the row")
        // A window held by its tab joins the window whose top bar it's over: the frontmost one there, in its bar only.
        let (behind, ahead) = (NSWindow(), NSWindow())
        let stack = [(window: ahead, frame: NSRect(x: 100, y: 100, width: 400, height: 300)), (window: behind, frame: NSRect(x: 0, y: 0, width: 800, height: 600))]
        expect(WindowTabs.bar(under: NSPoint(x: 300, y: 380), of: stack, height: 52) === ahead && WindowTabs.bar(under: NSPoint(x: 300, y: 300), of: stack, height: 52) == nil
               && WindowTabs.bar(under: NSPoint(x: 50, y: 580), of: stack, height: 52) === behind && WindowTabs.bar(under: NSPoint(x: 300, y: 580), of: stack, height: 52) === behind
               && WindowTabs.bar(under: NSPoint(x: 900, y: 580), of: stack, height: 52) == nil,
               "a held tab joins the window whose top bar the pointer is over, never one behind another window's page")

        let windows = ["One", "Two", "Three"].map { title -> NSWindow in
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 400), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = title
            window.tabbingIdentifier = "hashbrown.checks.tabs"
            return window
        }
        defer { windows.forEach { $0.close() } }
        windows[0].addTabbedWindow(windows[1], ordered: .above)
        windows[1].addTabbedWindow(windows[2], ordered: .above)
        guard let group = windows[0].tabGroup, group.windows.count == 3 else {
            return expect(false, "three windows off screen become tabs of one group", "\(windows[0].tabGroup?.windows.count ?? 0)")
        }
        group.selectedWindow = windows[0]
        let tabs = WindowTabs()
        tabs.attach(windows[0])
        expect(tabs.tabs.map(\.title) == ["One", "Two", "Three"] && tabs.tabs.map(\.selected) == [true, false, false],
               "the row lists the group's tabs in order, the open one marked", "\(tabs.tabs)")
        tabs.select(windows[2].windowNumber)
        tabs.read()
        expect(group.selectedWindow === windows[2] && tabs.tabs.map(\.selected) == [false, false, true], "picking a tab in the row opens it", "\(tabs.tabs)")
        tabs.move(windows[2].windowNumber, to: 0)
        expect(group.windows.map(\.title) == ["Three", "One", "Two"] && group.selectedWindow === windows[2] && tabs.tabs.map(\.title) == ["Three", "One", "Two"],
               "a tab moved to the front of the row is first in the group, and still the open one", "\(group.windows.map(\.title))")
        tabs.move(windows[1].windowNumber, to: 1)
        expect(group.windows.map(\.title) == ["Three", "Two", "One"] && group.selectedWindow === windows[2],
               "and a tab that isn't open moves without the open one changing", "\(group.windows.map(\.title))")
        tabs.move(windows[2].windowNumber, to: 2)
        expect(group.windows.map(\.title) == ["Two", "One", "Three"] && group.selectedWindow === windows[2],
               "the open tab moved to the end is last, the others in their order", "\(group.windows.map(\.title))")
        windows[1].isDocumentEdited = true
        tabs.read()
        expect(tabs.tabs.map(\.edited) == [true, false, false], "a page with unsaved edits is marked in the row", "\(tabs.tabs)")
        tabs.pullOut(windows[1].windowNumber)
        expect(group.windows.map(\.title) == ["One", "Three"] && tabs.tabs.map(\.title) == ["One", "Three"], "a tab pulled out leaves the row", "\(group.windows.map(\.title))")
    }

    /// More tabs than the bar has room for: the row scrolls, the + stays in view, and the row is at the same
    /// place in every tab of the window. (Seen on the test Mac, 2026-12-09: seven tabs in a 700-point window
    /// showed five, without their names, and no +.)
    static func checkTheTabsScroll() {
        expect(WindowTabs.reveal(6, of: 7, step: 100, room: 300, from: 0) == 400 && WindowTabs.reveal(0, of: 7, step: 100, room: 300, from: 400) == 0
               && WindowTabs.reveal(2, of: 7, step: 100, room: 300, from: 100) == 100 && WindowTabs.reveal(1, of: 3, step: 100, room: 300, from: 900) == 0,
               "the row scrolls no further than brings the open tab into view, and never past its end")
        let windows = (1...7).map { index -> NSWindow in
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 520, height: 300), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = "Page \(index)"
            window.tabbingIdentifier = "hashbrown.checks.scroll"
            return window
        }
        defer { windows.forEach { $0.contentView = nil; $0.close() } }
        for index in 1..<7 { windows[index - 1].addTabbedWindow(windows[index], ordered: .above) }
        guard let group = windows[0].tabGroup, group.windows.count == 7 else {
            return expect(false, "seven windows off screen become tabs of one group", "\(windows[0].tabGroup?.windows.count ?? 0)")
        }
        group.selectedWindow = windows[0]
        func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
            guard let view else { return [] }
            return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
        }
        // The first tab's row and the last one's: each tab is a window with a row of its own.
        let shown = [windows[0], windows[6]]
        for window in shown { window.contentView = NSHostingView(rootView: TabStrip(theme: .paper, tabs: WindowTabs()).frame(height: 52)) }
        func scroll(_ window: NSWindow) -> NSScrollView? { views(NSScrollView.self, in: window.contentView).first }
        func place(_ window: NSWindow) -> CGFloat { scroll(window)?.contentView.bounds.minX ?? -1 }
        func settle() {
            for _ in 0..<6 {
                windows.forEach { WindowTabs.models.object(forKey: $0)?.read() }
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                shown.forEach { $0.layoutIfNeeded() }
            }
        }
        settle()
        guard let first = scroll(windows[0]), let row = views(TabsHook.self, in: windows[0].contentView).first(where: { $0.row }), let content = first.documentView else {
            return expect(false, "the row of tabs is in a scroll view", "\(views(NSScrollView.self, in: windows[0].contentView).count) scroll views")
        }
        let end = row.convert(row.bounds, to: nil).maxX
        // After the tabs' capsule: the gap, the + and the bar's padding.
        expect(end + 8 + 30 + 12 <= 520.5, "with more tabs than fit, the + stays in view", "the tabs end at \(end) of 520")
        expect(content.frame.width >= 7 * TabStrip.narrowest && first.contentView.bounds.width < content.frame.width,
               "and the tabs keep the width their names need, the row scrolling", "\(content.frame.width) in \(first.contentView.bounds.width)")
        let most = content.frame.width - first.contentView.bounds.width

        group.selectedWindow = windows[6]
        settle()
        expect(abs(place(windows[6]) - most) < 1 && abs(place(windows[0]) - most) < 1, "the row scrolls to the open tab, in every tab of the window alike",
               "\(place(windows[6])) and \(place(windows[0])) of \(most)")
        // Scrolled by hand in the tab in front.
        if let front = scroll(windows[6]) {
            front.contentView.scroll(to: NSPoint(x: 100, y: 0))
            front.reflectScrolledClipView(front.contentView)
        }
        settle()
        expect(abs(place(windows[6]) - 100) < 1 && abs(place(windows[0]) - 100) < 1, "a row scrolled in one tab is at the same place in the others",
               "\(place(windows[6])) and \(place(windows[0]))")
        group.selectedWindow = windows[0]
        settle()
        expect(abs(place(windows[0])) < 1 && abs(place(windows[6])) < 1, "and the first tab, opened, brings the row back to its start", "\(place(windows[0])) and \(place(windows[6]))")
    }

    /// The sidebar's column has the width it was dragged to, within its limits, and gives way to the page.
    static func checkSidebarColumn() {
        expect(SidebarColumn.width(240, row: 1200, pageLeast: 430) == 240, "the sidebar has the width it was dragged to where the window has room")
        expect(SidebarColumn.width(900, row: 1200, pageLeast: 430) == SidebarColumn.widest && SidebarColumn.width(20) == SidebarColumn.narrowest,
               "never wider than its widest or narrower than its narrowest")
        expect(SidebarColumn.width(340, row: 700, pageLeast: 430) == 700 - PaneDivider.thickness - 430, "in a narrow window it gives way, so the page keeps its least width")
        expect(SidebarColumn.width(340, row: 500, pageLeast: 430) == SidebarColumn.narrowest, "down to its narrowest and no further")
    }

    static func checkOutlineResize() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hashbrown-outline-size-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            FolderTrees.shared.forget(folder)
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: SidebarRecord.file(for: folder))
            UserDefaults.hashbrown.removeObject(forKey: OutlineSplit.key)
        }
        // A file list longer than the sidebar, so the divider decides the split (with a short one, the Outline
        // takes whatever the list leaves: `checkOutlineSplitsByContent`).
        for index in 1...40 { try? Data("# F\n".utf8).write(to: folder.appendingPathComponent("file-\(index).md")) }
        let state = SidebarJumpState(folder: folder, current: folder.appendingPathComponent("page.md"))
        state.page.load(text: (1...35).map { "## Heading \($0)\n\nText.\n" }.joined(separator: "\n"), filename: "page.md", url: nil)
        let hosting = NSHostingView(rootView: SidebarJumpView(state: state))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 280, height: 640),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        let deadline = Date().addingTimeInterval(10)
        while FolderTrees.shared.trees[folder]?.files.count != 40 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        func scrollViews(in view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }
        func outlineHeight() -> CGFloat {
            hosting.layoutSubtreeIfNeeded()
            return scrollViews(in: hosting).first { !($0.documentView is NSTableView) && ($0.documentView?.bounds.height ?? 0) > 500 }?.contentView.bounds.height ?? 0
        }
        finishQueuedWork()
        let initial = outlineHeight()
        func resizeControl(in view: NSView) -> OutlineResizeView? {
            if let control = view as? OutlineResizeView { return control }
            return view.subviews.lazy.compactMap(resizeControl).first
        }
        let handle = resizeControl(in: hosting)
        expect(handle?.accessibilityLabel() == "Resize Outline" && handle?.accessibilityRole() == .slider,
               "the Outline divider is a named accessibility slider")
        let beforeAdjust = state.outlineHeight
        _ = handle?.accessibilityPerformIncrement()
        finishQueuedWork()
        expect(state.outlineHeight > beforeAdjust, "VoiceOver can enlarge the Outline through its divider")
        if let handle {
            let point = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
            func mouse(_ type: NSEvent.EventType, _ y: CGFloat) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: NSPoint(x: point.x, y: y), modifierFlags: [], timestamp: 0,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            if let down = mouse(.leftMouseDown, point.y), let dragged = mouse(.leftMouseDragged, point.y - 40) {
                let beforeDrag = state.outlineHeight
                handle.mouseDown(with: down)
                handle.mouseDragged(with: dragged)
                handle.mouseUp(with: dragged)
                finishQueuedWork()
                expect(state.outlineHeight < beforeDrag - 20, "dragging the divider changes the Outline height")
            } else { expect(false, "the offscreen window can send a divider drag") }

            // A steady drag upwards, laid out between its events as the window is (the owner: "extremely jittery").
            // The divider moves with the Outline, so reading the mouse against the divider itself made every other
            // event undo the one before.
            hosting.layoutSubtreeIfNeeded()
            let start = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
            let from = handle.height  // a drag starts from the height on screen, in whole rows
            var heights: [CGFloat] = []
            if let down = mouse(.leftMouseDown, start.y) {
                handle.mouseDown(with: down)
                for step in 1...12 {
                    guard let dragged = mouse(.leftMouseDragged, start.y + CGFloat(step) * 8) else { break }
                    handle.mouseDragged(with: dragged)
                    finishQueuedWork()
                    hosting.layoutSubtreeIfNeeded()
                    heights.append(state.outlineHeight)
                }
                handle.mouseUp(with: down)
            }
            expect(zip(heights, heights.dropFirst()).allSatisfy { $0 < $1 } && heights.last.map { abs($0 - (from + 96)) < 1 } == true,
                   "the Outline grows with every step of a drag up the sidebar, by as much as the mouse moved",
                   "from \(from): \(heights.map { Int($0) })")
        }
        state.outlineHeight = 340
        finishQueuedWork()
        let grown = outlineHeight()
        expect(grown > initial + 70 && grown < 340, "the Outline takes a taller share when its divider moves",
               "initial \(initial), grown \(grown)")
        expect(UserDefaults.hashbrown.double(forKey: OutlineSplit.key) == 340 && OutlineSplit.savedHeight() == 340,
               "the Outline height is saved for the next window and launch")
        state.outlineExpanded = false
        finishQueuedWork()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let collapsed = scrollViews(in: hosting).map { $0.contentView.bounds.height }.max() ?? 0
        expect(collapsed > grown + 100, "folding the Outline gives its space back to the file list",
               "grown \(grown), collapsed \(collapsed)")
        state.outlineExpanded = true
        finishQueuedWork()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let reopened = outlineHeight()
        expect(abs(reopened - grown) < 2, "opening the Outline restores its chosen height",
               "grown \(grown), reopened \(reopened), saved \(state.outlineHeight)")
        expect(OutlineSplit.height(10, in: 640) == 120 && OutlineSplit.height(900, in: 640) == 492,
               "the divider leaves minimum room for the Outline and the file list")
        _ = window
    }

    /// A watched folder is scanned again only for changes the sidebar would show. A build's output, Git's
    /// objects and other files it doesn't list used to have the whole folder scanned for each burst of them.
    static func checkWatchPassesOverBuilds() {
        let fm = FileManager.default
        let made = fm.temporaryDirectory.appendingPathComponent("hashbrown-watch-\(UUID().uuidString)", isDirectory: true)
        for sub in ["build", ".build/debug", ".git/objects/ab", "notes"] { try? fm.createDirectory(at: made.appendingPathComponent(sub), withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: made) }
        guard let real = realpath(made.path, nil) else { return expect(false, "a folder to watch") }
        defer { free(real) }
        let folder = URL(fileURLWithPath: String(cString: real), isDirectory: true)
        func write(_ names: [String]) { for name in names { try? Data(UUID().uuidString.utf8).write(to: folder.appendingPathComponent(name)) } }
        func wait(upTo seconds: Double, for done: () -> Bool) {
            let limit = Date().addingTimeInterval(seconds)
            while !done(), Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        write(["notes/a.md", "main.swift"])
        let trees = FolderTrees.shared
        defer {
            trees.forget(folder)
            try? fm.removeItem(at: SidebarRecord.file(for: folder))
        }
        trees.show(folder)
        wait(upTo: 10) { trees.trees[folder]?.files.count == 1 }
        // Past the pause the first scan asks for, so a change that matters would be scanned for at once.
        wait(upTo: 2.5) { false }
        let before = trees.scans[folder] ?? 0
        write(["build/out.o", "build/out.bin", ".build/debug/Core.o", ".git/objects/ab/cdef", ".git/index.lock", "main.swift", "notes/.a.md.swp"])
        wait(upTo: 3.5) { false }
        expect((trees.scans[folder] ?? 0) == before && trees.trees[folder]?.files.count == 1,
               "a build's output, Git's objects and files the sidebar doesn't list don't have the folder scanned again", "\((trees.scans[folder] ?? 0) - before) scans")
        write(["notes/b.md"])
        wait(upTo: 10) { trees.trees[folder]?.files.count == 2 }
        expect(trees.trees[folder]?.files.count == 2 && (trees.scans[folder] ?? 0) == before + 1, "a Markdown file written there does, once", "\((trees.scans[folder] ?? 0) - before) scans")
        wait(upTo: 2.5) { false }
        let listed = trees.scans[folder] ?? 0
        write([".git/index"])
        wait(upTo: 10) { (trees.scans[folder] ?? 0) > listed }
        expect((trees.scans[folder] ?? 0) == listed + 1, "and so does a repository's index, which the marks are read from", "\((trees.scans[folder] ?? 0) - listed) scans")
    }

    /// A listing no sidebar shows any more lets its folders go: no watch, no scans. Hide Folder on a
    /// folder already listed used to leave the plain listing scanning all of it, hidden folder too, until
    /// the app quit; so did turning Include JSON Files off, and taking a folder out of the sidebar.
    /// With the sidebar's own view, in windows that are never put on screen.
    static func checkSidebarLetsGo() {
        let fm = FileManager.default
        let made = fm.temporaryDirectory.appendingPathComponent("hashbrown-letgo-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: made.appendingPathComponent("build"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: made) }
        guard let real = realpath(made.path, nil) else { return expect(false, "a folder to list") }
        defer { free(real) }
        let folder = URL(fileURLWithPath: String(cString: real), isDirectory: true)
        let build = folder.appendingPathComponent("build", isDirectory: true)
        for name in ["a.md", "build/out.md", "data.json"] { try? Data("x".utf8).write(to: folder.appendingPathComponent(name)) }
        defer {
            for json in [false, true] { try? fm.removeItem(at: SidebarRecord.file(for: folder, json: json)) }
        }
        func wait(upTo seconds: Double, for done: () -> Bool) {
            let limit = Date().addingTimeInterval(seconds)
            while !done(), Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }
        func sidebar(_ workspace: Workspace) -> FolderSidebar { FolderSidebar(workspace: .constant(workspace), query: .constant(""), current: nil, searchRequests: 0) }
        func window(_ workspace: Workspace) -> (NSWindow, NSHostingView<FolderSidebar>) {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
            let hosting = NSHostingView(rootView: sidebar(workspace))
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            return (window, hosting)
        }
        var plain = Workspace()
        plain.add([folder])
        var hiding = plain
        hiding.hidden = [build]
        var withJSON = plain
        withJSON.includeJSON = true
        let shared = FolderTrees.shared
        func hidingListing() -> FolderTrees { FolderTrees.listing(json: false, hidden: hiding.hidden) }

        // One sidebar lists the folder, then hides a folder in it.
        let (first, firstView) = window(plain)
        wait(upTo: 10) { shared.trees[folder]?.files.count == 2 }
        expect(shared.shown.contains(folder), "a sidebar's folder is listed and watched", "\(shared.shown)")
        firstView.rootView = sidebar(hiding)
        wait(upTo: 10) { hidingListing().trees[folder]?.files.count == 1 && !shared.shown.contains(folder) }
        expect(hidingListing().shown.contains(folder) && !shared.shown.contains(folder) && shared.trees[folder] == nil,
               "after Hide Folder, the listing the sidebar had before lets the folder go", "still has it: \(shared.shown.contains(folder))")
        let scans = shared.scans[folder] ?? 0
        try? Data("x".utf8).write(to: build.appendingPathComponent("more.md"))
        wait(upTo: 2.5) { false }
        expect((shared.scans[folder] ?? 0) == scans && shared.trees[folder] == nil, "and a file written into the hidden folder has nothing scan it",
               "\((shared.scans[folder] ?? 0) - scans) scans")

        // A second sidebar lists the same folder plainly; the first shows its hidden folder again and then
        // hides it once more. The plain listing is the second sidebar's too, and stays.
        let (second, secondView) = window(plain)
        firstView.rootView = sidebar(plain)
        wait(upTo: 10) { shared.trees[folder]?.files.count == 3 }
        firstView.rootView = sidebar(hiding)
        wait(upTo: 10) { hidingListing().trees[folder]?.files.count == 1 }
        wait(upTo: 0.5) { false }
        expect(shared.shown.contains(folder) && shared.trees[folder]?.files.count == 3, "a listing another sidebar still shows keeps its folder", "\(shared.shown.contains(folder))")

        // Include JSON Files on, then off: the listing with JSON lets go.
        secondView.rootView = sidebar(withJSON)
        wait(upTo: 10) { FolderTrees.withJSON.trees[folder]?.files.count == 4 }
        expect(FolderTrees.withJSON.shown.contains(folder) && !shared.shown.contains(folder), "a sidebar that turns Include JSON Files on leaves the plain listing",
               "with JSON: \(FolderTrees.withJSON.shown.contains(folder)), plain: \(shared.shown.contains(folder))")
        secondView.rootView = sidebar(plain)
        wait(upTo: 10) { shared.trees[folder]?.files.count == 3 && !FolderTrees.withJSON.shown.contains(folder) }
        expect(!FolderTrees.withJSON.shown.contains(folder) && shared.shown.contains(folder), "and one that turns it off lets the listing with JSON go")

        // A folder taken out of the sidebar, and a sidebar that goes away.
        secondView.rootView = sidebar(Workspace())
        wait(upTo: 5) { !shared.shown.contains(folder) }
        expect(!shared.shown.contains(folder), "a folder taken out of the sidebar is let go")
        first.contentView = nil
        wait(upTo: 5) { !hidingListing().shown.contains(folder) }
        expect(!hidingListing().shown.contains(folder), "and so are a closed sidebar's folders")
        second.contentView = nil
    }

    /// A JSON file on the page: set out one value to a line, in the file's own key order and with its own
    /// escapes and numbers, and not to be edited. JSON that isn't JSON is shown as it is.
    static func checkJSON() {
        let source = #"{"zeta":1,"alpha":{"url":"https:\/\/example.com\/a","n":1.0},"list":[]}"#
        let page = Page("")
        page.controller.load(text: source, filename: "data.json", url: nil)
        expect(page.view.string == "{\n  \"zeta\": 1,\n  \"alpha\": {\n    \"url\": \"https:\\/\\/example.com\\/a\",\n    \"n\": 1.0\n  },\n  \"list\": []\n}\n",
               "a JSON file is shown re-indented, with its keys in the file's order and its values as written", page.view.string)
        page.controller.setEditing(true)
        page.type("X", after: "zeta")
        expect(!page.controller.canToggleEditing && !page.controller.editing && page.saved.isEmpty && !page.view.string.contains("zetaX"), "and it can't be edited", page.saved)
        let paths = Page("")
        let nested = #"{"a/b~c":[{"na\u006de":"x\/y","n":1.0},null]}"#
        paths.controller.load(text: nested, filename: "data.json", url: nil)
        paths.controller.jsonKeyQuery = "name"
        paths.controller.jumpToJSONField()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        expect(paths.controller.copyJSONField(pointer: true, to: board) == "/a~1b~0c/0/name" && board.string(forType: .string) == "/a~1b~0c/0/name",
               "JSON key search jumps to a decoded, correctly escaped pointer")
        expect(paths.controller.copyJSONField(pointer: false, to: board) == #""x\/y""#,
               "Copy Value keeps the displayed JSON token's escapes")
        expect(paths.controller.jsonFields.contains { $0.pointer == "/a~1b~0c/1" },
               "JSON array positions have pointer segments")
        expect(!paths.controller.canToggleEditing && paths.saved.isEmpty && paths.controller.sourceText.contains(#""na\u006de""#),
               "JSON navigation and copying leave the file read-only and its tokens unchanged")
        let broken = Page("")
        broken.controller.load(text: "{\"a\": 1,}\n// not JSON\n", filename: "data.json", url: nil)
        expect(broken.view.string == "{\"a\": 1,}\n// not JSON\n", "JSON that isn't JSON is shown as it is", broken.view.string)
    }

    static func checkHTMLFile() {
        let source = "<!doctype html>\r\n<style>h1{color: red}</style>\r\n<h1>Report</h1>\r\n"
        let page = Page("")
        page.controller.load(text: source, filename: "report.htm", url: nil)
        expect(page.controller.kind == .html && page.controller.sourceText == source && page.view.string == source,
               "HTML Source shows the file's exact text with its line endings")
        expect(page.controller.htmlHasStaticContent, "a static HTML report keeps its preview")
        let scripted = Page("")
        scripted.controller.load(text: "<div id='app'></div><script>document.getElementById('app').textContent='Loaded'</script><canvas></canvas>", filename: "report.html", url: nil)
        expect(!scripted.controller.htmlHasStaticContent && scripted.controller.sourceText.contains("<script>"),
               "a script-built blank preview is identified while its original source remains available")
        expect(scripted.controller.htmlHiddenNote == "2 items hidden: a script, a canvas" && page.controller.htmlHiddenNote == nil,
               "the bar says what the preview leaves out", String(describing: scripted.controller.htmlHiddenNote))
        let browser = HTMLFileView.browser()
        expect(browser.map { Bundle(url: $0)?.bundleIdentifier != AppIdentity.bundle } ?? false, "Open in Browser uses the browser, not Hashbrown",
               String(describing: browser))
        page.controller.setEditing(true)
        page.type("X", after: "Report")
        expect(!page.controller.canToggleEditing && !page.controller.editing && page.saved.isEmpty && page.view.string == source,
               "an HTML file cannot be edited or saved over")
        let contents = DocumentContents(text: source, pristine: Data(source.utf8))
        expect(contents.data == Data(source.utf8), "the document keeps HTML's original bytes")
        let bomSource = FilePrep.prepare(data: Data([0xEF, 0xBB, 0xBF]) + Data(source.utf8), filename: "report.html").text
        let bomPage = Page("")
        bomPage.controller.load(text: bomSource, filename: "report.html", url: nil)
        expect(bomPage.view.string == "\u{FEFF}" + source, "HTML Source keeps a leading UTF-8 BOM")
        let largeSource = "<p>😀</p>\n" + String(repeating: "<span>text</span>\n", count: 25_000)
        let largePage = Page("")
        largePage.controller.load(text: largeSource, filename: "report.html", url: nil)
        let ink = largePage.view.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        let textInk = largePage.view.textStorage?.attribute(.foregroundColor, at: 3, effectiveRange: nil) as? NSColor
        expect(largeSource.utf8.count > 350_000 && ink != nil && textInk != nil && !ink!.isEqual(textInk),
               "large HTML Source keeps syntax colouring past the plain-code limit")
    }

    private static func webView(in view: NSView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        return view.subviews.lazy.compactMap { webView(in: $0) }.first
    }

    private static func htmlWindow(_ file: URL) -> (NSWindow, WKWebView)? {
        guard let source = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 960, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: HTMLFileView(source: source, fileURL: file))
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: 960, height: 700)
        host.layoutSubtreeIfNeeded()
        var web = webView(in: host)
        let end = Date().addingTimeInterval(10)
        while web == nil && Date() < end {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
            web = webView(in: host)
        }
        return web.map { (window, $0) }
    }

    static func checkHTMLWebKit() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hb-html-web-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("report.html")
        let source = #"<style>h1{color:red}</style><h1>Report</h1><script>window.unsafe=1</script><form><input></form><iframe src="https://example.invalid"></iframe><a href="https://example.com">Open</a>"#
        try? source.write(to: file, atomically: true, encoding: .utf8)
        guard let (window, web) = htmlWindow(file) else { return expect(false, "the HTML preview creates a WebKit view") }
        _ = window
        let end = Date().addingTimeInterval(10)
        while (web.isLoading || web.url == nil) && Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        expect(web.configuration.defaultWebpagePreferences.allowsContentJavaScript == false,
               "HTML content JavaScript is disabled in WebKit")
        if let policy = web.navigationDelegate as? HTMLFileView.Coordinator {
            let outside = folder.deletingLastPathComponent().appendingPathComponent("outside.html")
            let inside = folder.appendingPathComponent("inside.html")
            let escaped = folder.appendingPathComponent("linked.html")
            let command = folder.appendingPathComponent("run.command")
            let executable = folder.appendingPathComponent("run.txt")
            try? "inside".write(to: inside, atomically: true, encoding: .utf8)
            try? "run".write(to: command, atomically: true, encoding: .utf8)
            try? "run".write(to: executable, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            try? FileManager.default.createSymbolicLink(at: escaped, withDestinationURL: outside)
            let decisions = [policy.mayOpen(URL(string: "https://example.com")!), policy.mayOpen(inside),
                             policy.mayOpen(command), policy.mayOpen(executable), policy.mayOpen(outside),
                             policy.mayOpen(escaped), policy.mayOpen(URL(string: "javascript:alert(1)")!)]
            expect(decisions == [true, true, false, false, false, false, false],
                   "only safe document links can open after a click", "\(decisions)")
        } else {
            expect(false, "the HTML preview has its link navigation policy")
        }
        var rule: WKContentRuleList?
        WKContentRuleListStore.default().lookUpContentRuleList(forIdentifier: "hashbrown-html-no-network") { found, _ in rule = found }
        let ruleEnd = Date().addingTimeInterval(5)
        while rule == nil && Date() < ruleEnd { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        expect(rule != nil, "a WebKit rule blocks network and file loads before preview")
        expect(web.url?.scheme == "about", "HTML links do not navigate on opening", "\(String(describing: web.url))")
        var result: Any?
        web.evaluateJavaScript("[document.querySelector('h1')?.textContent, document.querySelector('form') === null, document.querySelector('iframe') === null, typeof window.unsafe, performance.getEntriesByType('resource').length]") { value, _ in result = value }
        let scriptEnd = Date().addingTimeInterval(5)
        while result == nil && Date() < scriptEnd { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        if let values = result as? [Any] {
            expect(values.count == 5 && (values[0] as? String) == "Report" && (values[1] as? Bool) == true && (values[2] as? Bool) == true && (values[3] as? String) == "undefined" && (values[4] as? Int) == 0,
                   "WebKit renders the report without forms, frames, script execution or resource loads", "\(values)")
        } else {
            expect(false, "WebKit rendered HTML can be inspected", "\(String(describing: result))")
        }
        expect((try? String(contentsOf: file, encoding: .utf8)) == source, "WebKit preview never writes the HTML file")

        let git = folder.appendingPathComponent("git")
        try? FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
        if plainGit(git, ["init", "-q"]) != nil {
            let report = git.appendingPathComponent("new.html")
            try? "report".write(to: report, atomically: true, encoding: .utf8)
            expect(Git.status(of: git, html: true)[report.standardizedFileURL.path] == "U" && Git.status(of: git)[report.standardizedFileURL.path] == nil,
                   "Git marks HTML files only in a workspace that includes them")
        }
    }

    /// `--html-pictures file output-folder`: the HTML preview and source in off-screen windows.
    static func htmlPictures(_ file: URL, folder: URL) -> Bool {
        guard let (window, web) = htmlWindow(file), let source = try? String(contentsOf: file, encoding: .utf8) else { return false }
        _ = window
        let end = Date().addingTimeInterval(12)
        while (web.isLoading || web.url == nil) && Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        var image: NSImage?
        web.takeSnapshot(with: nil) { picture, _ in image = picture }
        let shotEnd = Date().addingTimeInterval(12)
        while image == nil && Date() < shotEnd { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        guard let image, let png = image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(using: .png, properties: [:]) else { return false }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let preview = folder.appendingPathComponent("preview.png")
        try? png.write(to: preview)

        let page = Page("")
        page.controller.load(text: source, filename: file.lastPathComponent, url: file)
        page.view.textContainerInset = NSSize(width: 24, height: 24)
        page.view.setFrameSize(NSSize(width: 960, height: 700))
        guard let bitmap = page.view.bitmapImageRepForCachingDisplay(in: page.view.bounds) else { return false }
        page.view.cacheDisplay(in: page.view.bounds, to: bitmap)
        guard let sourcePNG = bitmap.representation(using: .png, properties: [:]) else { return false }
        try? sourcePNG.write(to: folder.appendingPathComponent("source.png"))
        return FileManager.default.fileExists(atPath: preview.path) && FileManager.default.fileExists(atPath: folder.appendingPathComponent("source.png").path)
    }

    /// Live reload: in-place writes, swapped-in files, a file missing for a moment, and stopping.
    static func checkWatcher() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hashbrown-watch-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("watch.md")
        func write(_ text: String) { try? text.write(to: file, atomically: false, encoding: .utf8) }
        func swap(_ text: String) { try? text.write(to: file, atomically: true, encoding: .utf8) }
        func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        write("A")
        let watcher = FileWatch.Coordinator()
        var seen: [String] = []
        watcher.onChange = { seen.append($0); watcher.text = $0 }
        watcher.text = "A"
        watcher.watch(file)
        write("B"); wait(0.3)
        swap("C"); wait(0.6)
        write("D"); wait(0.3)
        expect(seen == ["B", "C", "D"], "live reload follows writes and swapped-in files", "\(seen)")
        if let handle = try? FileHandle(forWritingTo: file) {
            try? handle.write(contentsOf: Data("next text".utf8))
            wait(0.025)
            try? handle.truncate(atOffset: 4)
            try? handle.close()
            wait(0.32)
            expect(seen.last == "next" && !seen.contains("next text"), "a write followed by truncation records only the finished text", "\(seen)")
        } else { expect(false, "open the file for an in-place rewrite") }
        try? FileManager.default.moveItem(at: file, to: folder.appendingPathComponent("away.md"))
        wait(0.8)
        write("E"); wait(0.8)
        write("F"); wait(0.3)
        expect(seen.suffix(2) == ["E", "F"], "live reload resumes when a missing file comes back", "\(seen)")
        swap("G"); wait(0.05)
        watcher.stop()
        wait(0.5); write("H"); wait(0.3)
        expect(!seen.contains("H"), "a stopped watcher stays stopped", "\(seen)")

        let page = Page("Alpha\n")
        let window = NSWindow(contentRect: page.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        let contents = DocumentContents(text: page.controller.rawText, pristine: nil)
        page.controller.onCommit = { contents.edited($0) }
        let doc = ContentsDocument(contents)
        doc.addWindowController(NSWindowController(window: window))
        NSDocumentController.shared.addDocument(doc)
        defer { NSDocumentController.shared.removeDocument(doc) }
        let tabs = WindowTabs()
        tabs.attach(window)
        let saving = FileWatch.Coordinator()
        saving.page = page.controller
        saving.watch(file)
        defer { saving.stop() }
        page.type("X", after: "Alpha")
        // Typing and ⌘S are separate events. Finish the typing event's undo group before saving.
        wait(0.05)
        tabs.read()
        expect(tabs.tabs.first?.edited == true, "typing marks the tab edited")
        do {
            try doc.writeSafely(to: file, ofType: "net.daringfireball.markdown", for: .saveOperation)
            doc.updateChangeCount(.changeCleared)
        } catch { return expect(false, "save immediately after typing", error.localizedDescription) }
        wait(0.6)
        expect((try? Data(contentsOf: file)) == Data("AlphaX\n".utf8) && tabs.tabs.first?.edited == false,
               "an immediate save refreshes the edited dot without another keystroke")
    }

    /// The sidebar's scan and marks, and the history panel, on a repository whose own config names an fsmonitor,
    /// a clean filter and gpg for its signed commit: none of them runs. Plain git, first, runs all three.
    @MainActor static func checkGitRunsNoRepositoryProgram() {
        guard GitTool.available else { return }
        let fm = FileManager.default
        let made = fm.temporaryDirectory.appendingPathComponent("hashbrown-canary-\(UUID().uuidString)", isDirectory: true)
        let folder = made.appendingPathComponent("repo", isDirectory: true)
        let marker = made.appendingPathComponent("ran")
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: made) }
        func canary(_ role: String) -> String {
            let script = made.appendingPathComponent("canary-\(role)")
            try? "#!/bin/sh\necho \(role) >> '\(marker.path)'\ncat\n".write(to: script, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            return script.path
        }
        func ran() -> Set<String> { Set(((try? String(contentsOf: marker, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)) }
        let file = folder.appendingPathComponent("notes.md")
        try? "*.md filter=evil\n".write(to: folder.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
        try? "one\n".write(to: file, atomically: true, encoding: .utf8)
        plainGit(folder, ["init", "-q"])
        plainGit(folder, ["add", "-A"])
        plainGit(folder, ["commit", "-qm", "First"])
        // The commit again with a signature, so its history would want gpg to check it.
        let object = String(decoding: plainGit(folder, ["cat-file", "commit", "HEAD"]) ?? Data(), as: UTF8.self)
        try? object.replacingOccurrences(of: "\n\nFirst", with: "\ngpgsig -----BEGIN PGP SIGNATURE-----\n \n iQEz\n -----END PGP SIGNATURE-----\n\nFirst")
            .write(to: made.appendingPathComponent("signed"), atomically: true, encoding: .utf8)
        let hash = String(decoding: plainGit(folder, ["hash-object", "-t", "commit", "-w", made.appendingPathComponent("signed").path]) ?? Data(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        plainGit(folder, ["update-ref", "HEAD", hash])
        let config = folder.appendingPathComponent(".git/config")
        let armed = "[core]\n\tfsmonitor = \(canary("fsmonitor"))\n[filter \"evil\"]\n\tclean = \(canary("clean"))\n[log]\n\tshowSignature = true\n[gpg]\n\tprogram = \(canary("gpg"))\n"
        try? ((try? String(contentsOf: config, encoding: .utf8)) ?? "").appending(armed).write(to: config, atomically: true, encoding: .utf8)
        func dirty() {
            try? "two\n".write(to: file, atomically: true, encoding: .utf8)
            try? fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: file.path)
        }
        dirty()
        for arguments in [["status", "--porcelain=v1", "-z", "--untracked-files=all", "--", "*.md"], ["log", "--follow", "--format=%H", "--name-only", "--", "notes.md"]] {
            let plain = Process()
            plain.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            plain.arguments = ["-C", folder.path] + arguments
            plain.standardOutput = FileHandle.nullDevice
            plain.standardError = FileHandle.nullDevice
            // Not the checks' own input: the fsmonitor canary reads it, and would wait for good.
            plain.standardInput = FileHandle.nullDevice
            try? plain.run()
            plain.waitUntilExit()
        }
        expect(ran() == ["fsmonitor", "clean", "gpg"], "the canary repository is armed: plain git runs its fsmonitor, filter and gpg", "\(ran())")

        try? fm.removeItem(at: marker)
        dirty()
        let listing = FolderScan.listing(made)
        let marks = Git.status(of: listing.repositories)
        let page = Page("")
        page.controller.setEditing(false)
        page.controller.load(text: "two\n", filename: "notes.md", url: file)
        let end = Date().addingTimeInterval(5)
        while !page.controller.tracked, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        page.controller.toggleHistory()
        while page.controller.historyCommits.isEmpty || page.controller.historyLoading, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let commit = page.controller.historyCommits.first
        page.controller.selectHistory(commit)
        while page.controller.historyLoading, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        expect(marks[file.standardizedFileURL.path] == "M" && commit?.hash == hash && page.controller.headText == "one\n",
               "the sidebar marks the file and history lists and reads the signed commit", "\(marks) \(String(describing: commit)) \(page.controller.headText ?? "nil")")
        expect(ran().isEmpty, "showing the folder and its history runs no program the repository names", "\(ran())")
    }

    /// A fixture repository whose commits are a minute apart, so `git log` has one order: `history.md` is committed
    /// with each text in turn, by plain git (the checks' own commands, not the app's).
    static func gitFixture(_ steps: [(String, [String])]) -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hashbrown-fixture-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var minute = 0
        for (text, arguments) in steps {
            if !text.isEmpty { try? text.write(to: folder.appendingPathComponent("history.md"), atomically: true, encoding: .utf8) }
            minute += 1
            plainGit(folder, arguments, date: "2026-01-01T10:\(String(format: "%02d", minute)):00Z")
        }
        return folder
    }

    /// Plain git, as a person would run it, for the checks' own fixtures: not Hashbrown's (`GitTool`, in its sandbox,
    /// is for looking). The user's own settings and hooks are left out. What it printed, or nil if it failed.
    @discardableResult
    static func plainGit(_ folder: URL, _ arguments: [String], date: String = "2026-01-01T10:00:00Z") -> Data? {
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.arguments = ["-C", folder.path, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false"] + arguments
        git.environment = ["GIT_AUTHOR_DATE": date, "GIT_COMMITTER_DATE": date, "HOME": FileManager.default.temporaryDirectory.path,
                           "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1"]
        let pipe = Pipe()
        git.standardOutput = pipe
        git.standardError = FileHandle.nullDevice
        git.standardInput = FileHandle.nullDevice
        guard (try? git.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        git.waitUntilExit()
        return git.terminationStatus == 0 ? data : nil
    }

    /// A merge is a version of its own: one that resolved a conflict holds text no other commit has. Each commit that
    /// changed the file is listed once, merges too, and the newest is the text in HEAD, which the strip names.
    @MainActor static func checkHistoryListsMerges() {
        let folder = gitFixture([
            ("", ["init", "-q", "-b", "main"]),
            ("base line\n", ["add", "history.md"]), ("", ["commit", "-qm", "base"]),
            ("", ["checkout", "-qb", "side"]), ("side line\n", ["commit", "-qam", "side edit"]),
            ("", ["checkout", "-q", "main"]), ("main line\n", ["commit", "-qam", "main edit"]),
            ("", ["merge", "-q", "side"]), ("merged line\n", ["add", "history.md"]), ("", ["commit", "-qm", "merge resolved"]),
            ("", ["checkout", "-qb", "side2"]), ("side two\n", ["commit", "-qam", "side two edit"]),
            ("", ["checkout", "-q", "main"]), ("", ["merge", "-q", "--no-ff", "-m", "clean merge", "side2"]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("history.md")
        let commits = Git.history(of: file)
        expect(commits.map(\.subject) == ["clean merge", "side two edit", "merge resolved", "main edit", "side edit", "base"]
               && Set(commits.map(\.id)).count == commits.count,
               "history lists each commit that changed the file once, merges too", "\(commits.map(\.subject))")
        let resolved = commits.first { $0.subject == "merge resolved" }
        expect(resolved.flatMap { Git.version(of: file, at: $0) } == "merged line\n", "the merge that resolved a conflict shows its own text")
        expect(commits.first.flatMap { Git.version(of: file, at: $0) } == Git.head(of: file),
               "the newest listed version is the text in HEAD, which the strip names before a version is picked")
    }

    /// A version picked in the history is what the page is compared with only while something shows it: the panel,
    /// or the Compare pane opened from it. Closing them, or turning Edit on, goes back to the last commit, and the
    /// Compare pane is named after what it compares with.
    /// Every version listed can be opened, the oldest too: a file renamed on a branch that was merged (git shows the
    /// rename as deleting the old name), and a name with a space and accented letters (which git quotes unless `-z`).
    @MainActor static func checkHistoryOpensEveryVersion() {
        let fm = FileManager.default
        func repository(_ steps: [(write: (String, String)?, git: [String])]) -> URL {
            let folder = fm.temporaryDirectory.appendingPathComponent("hashbrown-rows-\(UUID().uuidString)", isDirectory: true)
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for (minute, step) in steps.enumerated() {
                if let (name, text) = step.write { try? text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8) }
                if !step.git.isEmpty { plainGit(folder, step.git, date: "2026-01-01T10:\(String(format: "%02d", minute)):00Z") }
            }
            return folder
        }
        let merged = repository([
            (nil, ["init", "-q", "-b", "main"]), (("notes.md", "Base note.\n"), ["add", "-A"]), (nil, ["commit", "-qm", "base"]),
            (nil, ["switch", "-qc", "side"]), (nil, ["mv", "notes.md", "renamed.md"]), (nil, ["commit", "-qm", "rename from side"]),
            (nil, ["switch", "-q", "main"]), (("other.txt", "Unrelated.\n"), ["add", "-A"]), (nil, ["commit", "-qm", "unrelated on main"]),
            (nil, ["merge", "-q", "-m", "merge side", "side"]),
        ])
        let accented = repository([
            (nil, ["init", "-q", "-b", "main"]), (("Rapport été.md", "Premier.\n"), ["add", "-A"]), (nil, ["commit", "-qm", "first"]),
            (("Rapport été.md", "Second.\n"), ["commit", "-qam", "second"]),
        ])
        // Names a parser must keep byte for byte: one that starts with a newline, one holding the characters a
        // record format might split on.
        let leading = "\nLeading newline.md", separators = "Record\u{1e}and\u{1f}unit.md"
        let odd = repository([
            (nil, ["init", "-q", "-b", "main"]), ((leading, "Top.\n"), []), ((separators, "Middle.\n"), ["add", "-A"]), (nil, ["commit", "-qm", "first"]),
            ((leading, "Top again.\n"), []), ((separators, "Middle again.\n"), ["commit", "-qam", "second"]),
        ])
        // A name git would read as a pattern beside a file the pattern matches, committed after it.
        let pattern = repository([
            (nil, ["init", "-q", "-b", "main"]), (("draft[1].md", "Literal filename text.\n"), ["add", "-A"]), (nil, ["commit", "-qm", "literal"]),
            (("draft[1].md", "Literal filename text, again.\n"), ["commit", "-qam", "literal again"]),
            (("draft1.md", "Similar filename text.\n"), ["add", "-A"]), (nil, ["commit", "-qm", "similar"]),
        ])
        defer { [merged, accented, odd, pattern].forEach { try? fm.removeItem(at: $0) } }
        let literal = pattern.appendingPathComponent("draft[1].md")
        let snapshot = Git.snapshot(of: literal, listing: true)
        let rows = snapshot.commits ?? []
        let blobs = rows.map { Git.version(of: literal, at: $0) }
        expect(rows.allSatisfy { $0.path == "draft[1].md" } && blobs.allSatisfy { $0?.hasPrefix("Literal filename text") == true },
               "a name with brackets lists only its own versions, not a file its pattern matches",
               "\(rows.map { "\($0.subject) → \($0.path)" }) \(blobs)")
        expect(blobs.first == snapshot.text && snapshot.text == "Literal filename text, again.\n", "and its first row is the text compared with",
               "\(String(describing: blobs.first)) \(String(describing: snapshot.text))")
        for (file, rows, oldest) in [(merged.appendingPathComponent("renamed.md"), ["merge side", "rename from side", "base"], ("notes.md", "Base note.\n")),
                                     (accented.appendingPathComponent("Rapport été.md"), ["second", "first"], ("Rapport été.md", "Premier.\n")),
                                     (odd.appendingPathComponent(leading), ["second", "first"], (leading, "Top.\n")),
                                     (odd.appendingPathComponent(separators), ["second", "first"], (separators, "Middle.\n")),
                                     (literal, ["literal again", "literal"], ("draft[1].md", "Literal filename text.\n"))] {
            let commits = Git.history(of: file)
            let texts = commits.map { Git.version(of: file, at: $0) }
            expect(commits.map(\.subject) == rows && !texts.contains(nil),
                   "every version of \(file.lastPathComponent) opens", "\(commits.map { "\($0.subject) → \($0.path)" }) \(texts)")
            expect(commits.last?.path == oldest.0 && texts.last == oldest.1, "and the oldest is read under the name it had then",
                   "\(String(describing: commits.last?.path)) \(String(describing: texts.last))")
        }
    }

    @MainActor static func checkHistoryBaseLetsGo() {
        let folder = gitFixture([
            ("", ["init", "-q", "-b", "main"]),
            ("# Notes\n\nOne.\n", ["add", "history.md"]), ("", ["commit", "-qm", "First"]),
            ("# Notes\n\nOne two.\n", ["commit", "-qam", "Second"]),
            ("# Notes\n\nOne two three.\n", ["commit", "-qam", "Third"]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("history.md")
        let working = "# Notes\n\nOne two three four.\n"
        try? working.write(to: file, atomically: true, encoding: .utf8)
        let head = "# Notes\n\nOne two three.\n"
        let page = Page("")
        page.controller.setEditing(false)
        page.controller.load(text: working, filename: "history.md", url: file)
        let controller = page.controller
        func wait(_ done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        func pickOldest() {
            if !controller.showHistory { controller.toggleHistory() }
            wait { controller.historyCommits.count == 3 && !controller.historyLoading }
            controller.selectHistory(controller.historyCommits.last)
            wait { controller.headText == "# Notes\n\nOne.\n" }
        }
        wait { controller.tracked && controller.headText == head }

        pickOldest()
        controller.toggleHistory()
        wait { controller.headText == head }
        expect(controller.selectedBase == nil && controller.headText == head && controller.comparisonTitle == "Changes since the last commit",
               "closing the history goes back to comparing with the last commit", "\(String(describing: controller.selectedBase)) \(controller.headText ?? "nil")")
        controller.toggleDiff()
        expect(controller.diff.contains { $0.text.contains("four") } && !controller.diff.contains { $0.text == "One." },
               "Compare after the history closed shows the changes since the last commit", "\(controller.diff.map(\.text))")
        controller.toggleDiff()

        pickOldest()
        let oldest = controller.selectedBase
        controller.toggleDiff()
        expect(!controller.showHistory && controller.selectedBase == oldest && controller.comparisonTitle == "Changes since \(oldest?.shortHash ?? "?")"
               && controller.diff.contains { $0.text == "One." },
               "Compare with Selected Version compares with that version, and is named after it", "\(controller.comparisonTitle) \(controller.diff.map(\.text))")
        controller.toggleDiff()
        wait { controller.headText == head }
        expect(controller.selectedBase == nil && controller.headText == head, "closing that Compare goes back to the last commit")

        pickOldest()
        controller.setEditing(true)
        wait { controller.headText == head }
        expect(!controller.showHistory && controller.selectedBase == nil && controller.headText == head && controller.changeCount == 1,
               "turning Edit on goes back to the last commit, and the count with it", "\(controller.changeCount)")
    }

    /// Two ways Sol found to see an older version's comparison where none is shown, or under the wrong name: opening
    /// the Markdown beside the page over Compare with Selected Version, which hid that pane and kept its version; and
    /// Compare opened while the last commit's text is still loading, which was named for the last commit while it
    /// still showed the older version's lines. The name, the lines and the marks come from one loaded version.
    @MainActor static func checkHistoryBaseTransitions() {
        let folder = gitFixture([
            ("", ["init", "-q", "-b", "main"]),
            ("# Notes\n\nOne.\n", ["add", "history.md"]), ("", ["commit", "-qm", "First"]),
            ("# Notes\n\nOne two.\n", ["commit", "-qam", "Second"]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("history.md")
        try? "# Notes\n\nOne two three.\n".write(to: file, atomically: true, encoding: .utf8)
        let head = "# Notes\n\nOne two.\n"
        let page = Page("")
        let controller = page.controller
        controller.setEditing(false)
        controller.load(text: "# Notes\n\nOne two three.\n", filename: "history.md", url: file)
        func wait(_ done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        func pickOldest() {
            if !controller.showHistory { controller.toggleHistory() }
            wait { controller.historyCommits.count == 2 && !controller.historyLoading }
            controller.selectHistory(controller.historyCommits.last)
            wait { controller.headText == "# Notes\n\nOne.\n" }
        }
        /// Whether the Compare pane's name and its lines speak of the same version.
        func agrees() -> Bool {
            controller.diff.contains { $0.text == "One." } == (controller.comparisonTitle != "Changes since the last commit")
        }
        wait { controller.tracked && controller.headText == head }

        pickOldest()
        controller.toggleDiff()
        controller.toggleSource()
        wait { controller.headText == head }
        expect(!controller.showDiff && controller.selectedBase == nil && controller.headText == head,
               "the Markdown beside the page closes Compare with Selected Version and lets its version go",
               "showDiff \(controller.showDiff), base \(String(describing: controller.selectedBase?.subject))")
        controller.toggleSource()
        expect(!controller.showDiff, "and closing the Markdown doesn't bring back the older comparison")

        pickOldest()
        controller.toggleHistory()
        controller.toggleDiff()
        expect(agrees(), "Compare opened while the last commit's text loads is named for the version it shows",
               "\(controller.comparisonTitle): \(controller.diff.map(\.text))")
        wait { controller.headText == head }
        expect(agrees() && controller.comparisonTitle == "Changes since the last commit" && !controller.diff.contains { $0.text == "One." },
               "and once it has loaded, name and lines are the last commit's", "\(controller.comparisonTitle): \(controller.diff.map(\.text))")
        controller.toggleDiff()
    }

    /// Every edit's card says what changed. A table cell, a link's address and added backticks change no words, so
    /// their cards show the Markdown lines that changed; a change of words still shows the words.
    @MainActor static func checkEditCardsAreNeverEmpty() {
        let committed = "# Notes\n\nMunicipal partners apply.\n\n| Item | Price |\n| --- | --- |\n| Potato | $100 |\n\nRead the [guide](https://example.com/a).\n\nRun npm install first.\n\n```\nalpha\nbeta\n```\n\n```\ngamma\n\ndelta\n```\n"
        let working = "# Notes\n\nTribal partners apply.\n\n| Item | Price |\n| --- | --- |\n| Potato | $180 |\n\nRead the [guide](https://example.com/b).\n\nRun `npm install` first.\n\n```\nalpha\n\nbeta\n```\n\n```\ngamma\ndelta\n```\n"
        let folder = gitFixture([("", ["init", "-q", "-b", "main"]), (committed, ["add", "history.md"]), ("", ["commit", "-qm", "First"])])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("history.md")
        try? working.write(to: file, atomically: true, encoding: .utf8)
        let page = Page("")
        page.controller.setEditing(false)
        page.controller.load(text: working, filename: "history.md", url: file)
        let end = Date().addingTimeInterval(5)
        while page.controller.reviewEdits.count < 6, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        let cards = page.controller.reviewEdits.map(\.shown)
        expect(cards.count == 6 && !cards.contains { $0.before.isEmpty && $0.after.isEmpty }, "no edit's card is empty", "\(cards)")
        expect(cards.contains { !$0.source && $0.before == "Municipal" && $0.after == "Tribal" }, "a change of words shows the words")
        expect(cards.contains { $0.source && $0.before == "| Potato | $100 |" && $0.after == "| Potato | $180 |" }, "a table cell's card shows the row's Markdown")
        expect(cards.contains { $0.source && $0.before.contains("example.com/a") && $0.after.contains("example.com/b") }, "a link's new address shows in its card")
        expect(cards.contains { $0.source && $0.after == "Run `npm install` first." }, "added backticks show in their card")
        // A blank line added inside a code block, and one taken out of another: no words, and an empty line to show.
        expect(cards.contains { $0.source && $0.before.isEmpty && $0.after == "(blank line)" }
               && cards.contains { $0.source && $0.before == "(blank line)" && $0.after.isEmpty },
               "a blank line added or removed says so in its card", "\(cards)")
    }

    /// A whole block added or taken out (a rule, a table) has nothing on the other side: its card shows the block,
    /// never a "(blank line)" that wasn't there.
    @MainActor static func checkWholeBlockCards() {
        let plain = "# Notes\n\nOne.\n\nTwo.\n"
        let blocks = "# Notes\n\nOne.\n\n---\n\nTwo.\n\n| Item | Price |\n| --- | --- |\n| Potato | $100 |\n"
        for (committed, working, added) in [(plain, blocks, true), (blocks, plain, false)] {
            let folder = gitFixture([("", ["init", "-q", "-b", "main"]), (committed, ["add", "history.md"]), ("", ["commit", "-qm", "First"])])
            defer { try? FileManager.default.removeItem(at: folder) }
            let file = folder.appendingPathComponent("history.md")
            try? working.write(to: file, atomically: true, encoding: .utf8)
            let page = Page("")
            page.controller.setEditing(false)
            page.controller.load(text: working, filename: "history.md", url: file)
            let end = Date().addingTimeInterval(5)
            while page.controller.reviewEdits.count < 2, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            let cards = page.controller.reviewEdits.map(\.shown)
            let shown = cards.map { added ? $0.after : $0.before }, other = cards.map { added ? $0.before : $0.after }
            expect(cards.count == 2 && shown.contains("---") && shown.contains { $0.contains("| Potato | $100 |") } && other.allSatisfy(\.isEmpty),
                   "a rule and a table \(added ? "added" : "taken out") show in their cards, with nothing on the other side", "\(cards)")
        }
    }

    /// The audit's notes.md (Fable F3, F7): a paragraph added just above one that was edited, and the section's last
    /// line taken out, as committed and as on the page.
    static let notesCommitted = "# Release notes\n\nIntroductory paragraph that stays the same.\n\n## Features\n\n- Reader\n- Editor\n- Quick Look\n\n| Item | Price | Link |\n|------|------:|------|\n| Potato | $100 | [site](https://example.com/a) |\n| Onion | $25 | [site](https://example.com/b) |\n\n## Details\n\nA paragraph that will be edited later. It has `code` in it.\n\nFinal line to be removed later.\n\n## Appendix\n\nAdded in the third commit.\n"
    static let notesWorking = notesCommitted.replacingOccurrences(of: "$100", with: "$180").replacingOccurrences(of: "example.com/b", with: "example.com/changed")
        .replacingOccurrences(of: "A paragraph that will be edited later. It has `code` in it.\n\nFinal line to be removed later.\n",
                              with: "A brand new uncommitted paragraph.\n\nA paragraph that will be edited later. It has `kode` in it.\n\n")

    /// A page showing its history against `committed`, with no repository: the committed blocks are set as `refreshHead` sets them.
    @MainActor static func pageInHistory(_ working: String = notesWorking, committed: String = notesCommitted) -> Page {
        let page = Page("")
        page.controller.setEditing(false)
        page.controller.load(text: working, filename: "notes.md", url: nil)
        page.controller.headBlocks = MDDocument.parse(committed).blocks.map { MarkdownSerializer.serialize([$0]) }
        page.controller.showHistory = true
        page.controller.compareWithHead()
        return page
    }

    /// An added paragraph just above an edited one, with a removal anchored to it: the page shows the paragraph once,
    /// whole, and the removed line beside it (it was printed twice, run together, and the removal lost).
    @MainActor static func checkAddedBlockShownOnce() {
        let text = pageInHistory().view.string
        expect(text.components(separatedBy: "A brand new uncommitted paragraph.").count == 2 && !text.contains("paragraph.brand"),
               "an added paragraph above an edited one shows once, whole", text)
        expect(text.contains("Final line to be removed later."), "and the line taken out still shows", text)
    }

    /// A list item added and a table cell changed (Fable F7): the history marks the item's words and not a bullet, the cell
    /// that changed and not the others; and the current-change highlight is on the added item, not the list's first
    /// bullet, in the history and with only the margin's marks.
    @MainActor static func checkChangesMarkedWhereTheyAre() {
        let rewrite = Page(String(repeating: "New words.\n\n", count: 201))
        rewrite.controller.headBlocks = Array(repeating: "Old words.", count: 201)
        rewrite.controller.compareWithHead()
        expect(rewrite.controller.reviewEdits.count == 402, "a large rewrite keeps all removals and additions")
        let committed = "# Features\n\n- Reader\n- Editor\n\n| Item | Price |\n| --- | --- |\n| Potato | $100 |\n| Onion | $25 |\n"
        let working = "# Features\n\n- Reader\n- Editor\n- Quick Look\n\n| Item | Price |\n| --- | --- |\n| Potato | $180 |\n| Onion | $25 |\n"
        let page = pageInHistory(working, committed: committed)
        let storage = page.view.textStorage!
        func marked(_ words: String) -> Bool {
            let found = (storage.string as NSString).range(of: words)
            return found.location != NSNotFound && storage.attribute(ReviewKey.added, at: found.location, effectiveRange: nil) != nil
        }
        var bullets = 0
        storage.enumerateAttribute(HBKey.marker, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value != nil, storage.attribute(ReviewKey.added, at: range.location, effectiveRange: nil) != nil { bullets += 1 }
        }
        expect(marked("Quick Look") && !marked("Reader") && !marked("Editor") && bullets == 0, "an added list item's words are marked, not a bullet or the other items",
               "\(marked("Quick Look")) \(marked("Reader")) \(marked("Editor")) \(bullets)")
        func fields(_ view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? fields($0) } }
        let table = page.controller.widgets.liveViews.compactMap { $0 as? TableBlockView }.first
        let cells = table.map(fields)?.filter { $0.attributedStringValue.length > 0 && $0.attributedStringValue.attribute(ReviewKey.added, at: 0, effectiveRange: nil) != nil }.map(\.stringValue)
        expect(cells == ["$180"], "a changed table marks the cell that changed", "\(String(describing: cells))")

        let text = storage.string as NSString
        page.view.setSelectedRange(NSRange(location: 0, length: 0))
        let list = page.controller.jumpToChange(1)
        let run = list.map { page.controller.changedRun(at: $0) }
        expect(run.map(text.substring) == "Quick Look", "stepping to the list's change shows the added item", "\(String(describing: run.map(text.substring)))")
        page.controller.showHistory = false
        page.controller.rebuild()
        let plain = page.view.string as NSString
        let start = page.controller.shown.order.first { page.controller.changes[$0.id] != nil }?.range.location
        expect(start.map { plain.substring(with: page.controller.changedRun(at: $0)) } == "Quick Look", "and so it does with only the margin's marks",
               "\(String(describing: start.map { plain.substring(with: page.controller.changedRun(at: $0)) }))")

        // Sol, round 2: a task ticked and nothing else changed. The highlight is that task's words, not the first one's.
        let tasks = pageInHistory("- [ ] Routine\n- [x] Deadline\n", committed: "- [ ] Routine\n- [ ] Deadline\n")
        tasks.view.setSelectedRange(NSRange(location: 0, length: 0))
        let ticked = tasks.controller.jumpToChange(1).map { (tasks.view.string as NSString).substring(with: tasks.controller.changedRun(at: $0)) }
        tasks.controller.showHistory = false
        tasks.controller.rebuild()
        let tickedPlain = tasks.controller.shown.order.first { tasks.controller.changes[$0.id] != nil }
            .map { (tasks.view.string as NSString).substring(with: tasks.controller.changedRun(at: $0.range.location)) }
        expect(ticked == "Deadline" && tickedPlain == "Deadline", "a task ticked is the one highlighted, with the history and with the margin's marks",
               "\(String(describing: ticked)), \(String(describing: tickedPlain))")

        // And a row put in above a row whose price changed: the new row is marked whole, the other only at its price.
        let rows = pageInHistory("| Item | Price |\n| --- | --- |\n| Onion | $100 |\n| Potato | $180 |\n", committed: "| Item | Price |\n| --- | --- |\n| Potato | $100 |\n")
        let grid = rows.controller.widgets.liveViews.compactMap { $0 as? TableBlockView }.first.map(fields) ?? []
        let states = grid.filter { $0.tag >= 1000 }.sorted { $0.tag < $1.tag }.map { field in
            "\(field.stringValue) \(field.attributedStringValue.length > 0 && field.attributedStringValue.attribute(ReviewKey.added, at: 0, effectiveRange: nil) != nil)"
        }
        expect(states == ["Onion true", "$100 true", "Potato false", "$180 true"], "a row put in above a changed one is marked whole, the changed one at its change", "\(states)")
    }

    /// The Compare pane (Fable F18): it says what it compares with, a changed line's row runs the pane's width, in a
    /// line paired with what it became only the words that changed are marked, and the toolbar's ± is lit while it shows.
    @MainActor static func checkComparePane() {
        let text = DiffPane.text(LineDiff.lines(old: notesCommitted, new: notesWorking), theme: .dark)
        let string = text.string as NSString
        func row(_ words: String) -> NSTextBlock? {
            let found = string.range(of: words)
            guard found.location != NSNotFound else { return nil }
            return (text.attribute(.paragraphStyle, at: found.location, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.first
        }
        expect(row("Final line") != nil && row("A brand new") != nil && row("## Details") == nil, "a changed line is a row the pane's width, an unchanged one isn't",
               "\(String(describing: row("Final line"))) \(String(describing: row("## Details")))")
        func marked(_ word: String, in line: String) -> Bool {
            let at = string.range(of: line)
            let found = string.range(of: word, range: at)
            return found.location != NSNotFound && text.attribute(.backgroundColor, at: found.location, effectiveRange: nil) != nil
        }
        let (was, now) = ("A paragraph that will be edited later. It has `code` in it.", "A paragraph that will be edited later. It has `kode` in it.")
        expect(marked("code", in: was) && marked("kode", in: now) && !marked("paragraph", in: was) && !marked("paragraph", in: now),
               "in a changed line, the words that changed are marked, not the rest", text.string)

        let folder = gitFixture([("", ["init", "-q", "-b", "main"]), ("# Notes\n\nOne.\n", ["add", "history.md"]), ("", ["commit", "-qm", "First version"])])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("history.md")
        try? "# Notes\n\nOne two.\n".write(to: file, atomically: true, encoding: .utf8)
        let page = Page("")
        page.controller.setEditing(false)
        page.controller.load(text: "# Notes\n\nOne two.\n", filename: "history.md", url: file)
        let controller = page.controller
        func wait(_ done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        wait { controller.tracked && controller.headText != nil }
        controller.toggleDiff()
        wait { controller.comparisonHeader.contains("First version") }
        let hash = controller.historyCommits.first?.shortHash ?? "?"
        expect(controller.comparisonHeader == "Working copy vs \(hash) · First version", "the Compare pane says what it compares with", controller.comparisonHeader)
        expect(controller.showingChanges, "and the toolbar's ± is lit while it shows")
        controller.toggleDiff()

        // Sol, round 2: a commit made while the page is closed to History, and the page's text read again. Compare
        // names the version its lines are from, or no version until it knows: never the one before.
        controller.toggleHistory()
        wait { controller.historyCommits.count == 1 && !controller.historyLoading }
        controller.toggleHistory()
        try? "# Notes\n\nSecond text.\n".write(to: file, atomically: true, encoding: .utf8)
        _ = plainGit(folder, ["commit", "-qam", "Second version"], date: "2026-01-01T11:00:00Z")
        try? "# Notes\n\nOne two.\n".write(to: file, atomically: true, encoding: .utf8)
        controller.refreshHead()
        wait { controller.headText == "# Notes\n\nSecond text.\n" }
        controller.toggleDiff()
        let early = controller.comparisonHeader
        wait { controller.comparisonHeader.contains("Second version") }
        let second = controller.historyCommits.first?.shortHash ?? "?"
        expect(controller.headText == "# Notes\n\nSecond text.\n" && !early.contains("First version") && controller.comparisonHeader == "Working copy vs \(second) · Second version",
               "Compare names the version its lines are from, not the one before", "\(early), then \(controller.comparisonHeader)")
        controller.toggleDiff()

        // Sol, round 2b: a later commit that leaves this file alone. The last commit isn't the file's newest version,
        // and Compare still names that version once the list is in.
        try? "Elsewhere.\n".write(to: folder.appendingPathComponent("other.md"), atomically: true, encoding: .utf8)
        _ = plainGit(folder, ["add", "other.md"])
        _ = plainGit(folder, ["commit", "-qm", "Unrelated tip"], date: "2026-01-01T12:00:00Z")
        let tip = String(decoding: plainGit(folder, ["rev-parse", "HEAD"]) ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        controller.toggleDiff()
        wait { controller.headRevision == tip && !controller.historyLoading }
        expect(controller.historyCommits.first?.subject == "Second version" && controller.comparisonHeader == "Working copy vs \(second) · Second version",
               "and after a later commit that leaves the file alone", "\(controller.historyCommits.map(\.subject)): \(controller.comparisonHeader)")
        controller.toggleDiff()
    }

    /// A removal is marked between the blocks it stood between, and listed there among the edits: a section's last line
    /// after the section's edited paragraph, before the next heading (it was marked at the section's top, above a
    /// paragraph added there); the file's last paragraph after the last block, though the heading above it changed too.
    @MainActor static func checkRemovalMarkedWhereItWas() {
        let page = pageInHistory()
        let controller = page.controller
        let appendix = controller.document.blocks.first { $0.plainText == "Appendix" }?.id.uuidString ?? "none"
        let text = page.view.string as NSString
        let (gone, kode, next) = (text.range(of: "Final line to be removed later."), text.range(of: "kode"), text.range(of: "Appendix"))
        expect(controller.removedBefore == [appendix] && !controller.removedAtEnd, "a section's last line taken out is marked before the next heading",
               "\(controller.removedBefore) \(appendix) \(controller.removedAtEnd)")
        expect(kode.location < gone.location && gone.location < next.location, "and shown there, after the section's edited paragraph", text as String)
        let size = (page.view.textStorage?.attribute(.font, at: gone.location, effectiveRange: nil) as? NSFont)?.pointSize
        expect(size == HBMetrics.body(controller.zoom), "in a paragraph's size, not the heading's after it", "\(String(describing: size))")
        let edits = controller.reviewEdits
        let (removal, edited) = (edits.firstIndex { $0.before.hasPrefix("Final line") }, edits.firstIndex { $0.after.contains("kode") })
        expect(removal != nil && edited != nil && removal! == edited! + 1, "and listed after that paragraph's edit", "\(edits.map { $0.after.isEmpty ? "- " + $0.before : $0.after })")

        let atEnd = pageInHistory(notesCommitted.replacingOccurrences(of: "## Appendix\n\nAdded in the third commit.\n", with: "## Appendix and more\n"))
        expect(atEnd.controller.removedAtEnd && atEnd.controller.removedBefore.isEmpty, "the file's last paragraph taken out is marked after the last block",
               "\(atEnd.controller.removedBefore) \(atEnd.controller.removedAtEnd)")
        let end = atEnd.view.string as NSString
        expect(end.range(of: "Added in the third commit.").location > end.range(of: "Appendix and more").location, "and shown there", end as String)

        // Two paragraphs taken out at the end (Sol, round 2): shown in their order, each on its own line.
        let two = pageInHistory("# Notes\n\nKept.\n", committed: "# Notes\n\nKept.\n\nFirst deleted paragraph.\n\nSecond deleted paragraph.\n")
        let tail = two.view.string.trimmingCharacters(in: .newlines)
        expect(tail.hasSuffix("First deleted paragraph.\nSecond deleted paragraph."), "two paragraphs taken out at the end show in their order, one to a line",
               tail.debugDescription)
    }

    /// The approved pictures' document (hashbrown-prep-pictures, history-*.png): three commits, two words changed
    /// since, and a price that changed in a table.
    static let briefCommits = [
        "# Community Lending Brief\n\nA working summary of the program's application rules and reporting dates.\n\n## Eligibility\n\nCommunity lenders and partners may apply for planning support.\n\n## Reporting\n\nProjects send a quarterly progress report.\n\n## Pricing\n\n| Item | Price |\n| --- | --- |\n| Review | $100 |\n",
        "# Community Lending Brief\n\nA working summary of the program's application rules and reporting dates.\n\n## Eligibility\n\nCommunity lenders and municipal partners may apply for planning support.\n\nLocal partners may apply after a regional review.\n\n## Reporting\n\nProjects send a quarterly progress report.\n\n## Pricing\n\n| Item | Price |\n| --- | --- |\n| Review | $100 |\n",
        "# Community Lending Brief\n\nA working summary of the program's application rules and reporting dates.\n\n## Eligibility\n\nCommunity lenders and municipal partners may apply for planning support.\n\nLocal partners may apply after a regional review.\n\n## Application timeline\n\nApplications close on December 15.\n\n## Reporting\n\nProjects send a quarterly progress report.\n\n## Pricing\n\n| Item | Price |\n| --- | --- |\n| Review | $100 |\n",
    ]
    static let briefWorking = briefCommits[2].replacingOccurrences(of: "municipal", with: "tribal").replacingOccurrences(of: "quarterly", with: "monthly")
        .replacingOccurrences(of: "$100", with: "$180")

    static func briefFixture() -> URL {
        gitFixture([("", ["init", "-q", "-b", "main"]),
                    (briefCommits[0], ["add", "history.md"]), ("", ["commit", "-qm", "Add community lending brief"]),
                    (briefCommits[1], ["commit", "-qam", "Expand eligible partners"]),
                    (briefCommits[2], ["commit", "-qam", "Extend application window"])])
    }

    /// A commit made while the history is open (from a terminal, say): when Hashbrown next reads HEAD, the list is read
    /// again with it, so the row checked as the last commit is the commit whose text the page is compared with; and
    /// a version picked before isn't taken for the last commit any more.
    @MainActor static func checkHistoryFollowsANewCommit() {
        let folder = gitFixture([
            ("", ["init", "-q", "-b", "main"]),
            ("# Notes\n\nOne.\n", ["add", "history.md"]), ("", ["commit", "-qm", "First"]),
            ("# Notes\n\nOne two.\n", ["commit", "-qam", "Second"]),
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("history.md")
        let page = Page("")
        let controller = page.controller
        controller.setEditing(false)
        controller.load(text: "# Notes\n\nOne two three.\n", filename: "history.md", url: file)
        func wait(_ done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        wait { controller.tracked }
        controller.toggleHistory()
        wait { controller.historyCommits.count == 2 && !controller.historyLoading }
        expect(controller.comparisonCommit?.subject == "Second" && controller.comparingWithLastCommit, "the last commit is checked on opening")

        try? "# Notes\n\nOne two three.\n".write(to: file, atomically: true, encoding: .utf8)
        plainGit(folder, ["commit", "-qam", "Third"], date: "2026-01-01T11:00:00Z")
        controller.refreshHead()
        wait { controller.headText == "# Notes\n\nOne two three.\n" && controller.historyCommits.count == 3 }
        expect(controller.comparisonCommit?.subject == "Third" && controller.comparingWithLastCommit,
               "after a new commit, the checked row is the commit whose text the page is compared with",
               "\(String(describing: controller.comparisonCommit?.subject)) of \(controller.historyCommits.map(\.subject))")

        controller.selectHistory(controller.historyCommits.first)
        wait { controller.loadedBase?.subject == "Third" }
        try? "# Notes\n\nOne two three four.\n".write(to: file, atomically: true, encoding: .utf8)
        plainGit(folder, ["commit", "-qam", "Fourth"], date: "2026-01-01T12:00:00Z")
        controller.refreshHead()
        wait { controller.historyCommits.count == 4 }
        expect(controller.comparisonCommit?.subject == "Third" && !controller.comparingWithLastCommit,
               "a version picked before a newer commit counts as older, not as the last commit",
               "\(String(describing: controller.comparisonCommit?.subject)), last commit: \(controller.comparingWithLastCommit)")
    }

    /// Sol's sequence: a change is staged, the page loads (compared with the commit before), the staged text is
    /// committed without the file being written, and History opens. The list and the text it's compared with come
    /// from one commit, so the checked row is the commit whose text is shown; a second read begun later wins.
    @MainActor static func checkHistoryOpensOnOneCommit() {
        let first = "# Notes\n\nOne.\n", second = "# Notes\n\nOne two.\n", third = "# Notes\n\nOne two three.\n"
        let folder = gitFixture([("", ["init", "-q", "-b", "main"]), (first, ["add", "history.md"]), ("", ["commit", "-qm", "First"])])
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("history.md")
        try? second.write(to: file, atomically: true, encoding: .utf8)
        plainGit(folder, ["add", "history.md"])
        let page = Page("")
        let controller = page.controller
        controller.setEditing(false)
        controller.load(text: second, filename: "history.md", url: file)
        func wait(_ done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        wait { controller.tracked && controller.headText == first }
        plainGit(folder, ["commit", "-qm", "Second"], date: "2026-01-01T11:00:00Z")
        controller.toggleHistory()
        wait { controller.historyCommits.count == 2 && !controller.historyLoading && controller.headText == second }
        expect(controller.comparisonCommit?.subject == "Second" && controller.headText == second && controller.reviewEdits.isEmpty,
               "History opened after a commit checks the commit whose text the page is compared with",
               "checked \(String(describing: controller.comparisonCommit?.subject)), text \(controller.headText == second ? "Second" : "First"), \(controller.reviewEdits.count) edits")

        try? third.write(to: file, atomically: true, encoding: .utf8)
        plainGit(folder, ["commit", "-qam", "Third"], date: "2026-01-01T12:00:00Z")
        controller.refreshHead()
        controller.refreshHead()
        wait { controller.historyCommits.count == 3 && controller.headText == third }
        expect(controller.comparisonCommit?.subject == "Third" && controller.headText == third && controller.historyCommits.first?.subject == "Third",
               "of two reads begun one after the other, the later one's commit is shown and checked")
    }

    /// The history panel's words: counts that agree with their number, a commit titled with its message, the version
    /// compared with checked from the start, and each edit titled with its section, as the approved pictures have it.
    @MainActor static func checkHistoryWording() {
        expect(HistoryText.count(1, "edit") == "1 edit" && HistoryText.count(2, "uncommitted edit") == "2 uncommitted edits"
               && HistoryText.count(0, "edit") == "0 edits", "the history's counts agree with their number")
        let folder = briefFixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("history.md")
        try? briefWorking.write(to: file, atomically: true, encoding: .utf8)
        let page = Page("")
        let controller = page.controller
        controller.setEditing(false)
        controller.load(text: briefWorking, filename: "history.md", url: file)
        func wait(_ done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        wait { controller.tracked && controller.reviewEdits.count == 3 }
        controller.toggleHistory()
        wait { controller.historyCommits.count == 3 && !controller.historyLoading }
        expect(controller.historyCommits.map(\.subject) == ["Extend application window", "Expand eligible partners", "Add community lending brief"]
               && controller.comparisonCommit == controller.historyCommits.first && controller.comparingWithLastCommit,
               "on opening, the last commit is the version compared with, so its row is checked", "\(controller.historyCommits.map(\.subject))")
        let titles = controller.reviewEdits.map(controller.editTitle)
        expect(titles == ["Eligibility wording", "Reporting wording", "Pricing table"], "each edit is titled with its section", "\(titles)")
        controller.selectHistory(controller.historyCommits.last)
        wait { controller.headText == briefCommits[0] }
        expect(!controller.comparingWithLastCommit, "an older version picked counts edits since that version, not uncommitted ones")
    }

    /// `--history-pictures folder`: the history strip, the page and the panel as the approved pictures show them, in
    /// Everforest light and Synthwave '84 dark, as `history-light.png`, `history-dark.png` and `history-light-table.png`.
    static func historyPictures(to folder: String) -> Bool {
        let repo = briefFixture()
        defer { try? FileManager.default.removeItem(at: repo) }
        let file = repo.appendingPathComponent("history.md")
        try? briefWorking.write(to: file, atomically: true, encoding: .utf8)
        AppState.shared.lightTheme = "everforest"
        AppState.shared.darkTheme = "synthwave-84"
        var written = true
        for dark in [false, true] {
            let controller = PageController()
            controller.setTheme(dark: dark)
            controller.load(text: briefWorking, filename: "history.md", url: file)
            let size = CGSize(width: 1000, height: 640)
            let view = VStack(spacing: 0) {
                HistoryStrip(page: controller)
                HStack(spacing: 0) {
                    PageRepresentable(page: controller)
                    VersionHistoryPanel(page: controller).frame(width: 300)
                }
            }
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: controller.theme.paper))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(origin: .zero, size: size)
            window.contentView = hosting
            let end = Date().addingTimeInterval(5)
            while !controller.tracked, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            controller.toggleHistory()
            while (controller.historyCommits.isEmpty || controller.historyLoading), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
            finishQueuedWork()
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            hosting.layoutSubtreeIfNeeded()
            // Then, in light, the card of the edit that changed no words: the price in the table.
            for edit in dark ? [0] : [0, 2] {
                controller.selectedReviewEdit = edit
                finishQueuedWork()
                hosting.layoutSubtreeIfNeeded()
                let name = "history-\(dark ? "dark" : "light")\(edit == 0 ? "" : "-table").png"
                guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { written = false; continue }
                hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
                guard let png = bitmap.representation(using: .png, properties: [:]),
                      (try? png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))) != nil else { written = false; continue }
                print(name)
            }
        }
        return written
    }

    @MainActor static func checkVersionHistory() {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("hashbrown-history-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent("history.md")
        let first = "# History\n\nMunicipal partners apply.\n\nReports are quarterly.\n"
        let head = "# History\n\nMunicipal partners apply now.\n\nReports are quarterly.\n"
        let working = "# History\n\nTribal partners apply now.\n\nReports are monthly.\n"
        expect(plainGit(folder, ["init", "-q"]) != nil, "history fixture initializes a repository")
        try? first.write(to: file, atomically: true, encoding: .utf8)
        plainGit(folder, ["add", "history.md"])
        plainGit(folder, ["-c", "user.name=Fixture Author", "commit", "-qm", "First version"], date: "2026-01-01T10:01:00Z")
        try? head.write(to: file, atomically: true, encoding: .utf8)
        plainGit(folder, ["add", "history.md"])
        plainGit(folder, ["-c", "user.name=Fixture Author", "commit", "-qm", "Second version"], date: "2026-01-01T10:02:00Z")
        try? working.write(to: file, atomically: true, encoding: .utf8)
        let bytes = (try? Data(contentsOf: file)) ?? Data()
        let page = Page("")
        page.controller.setEditing(false)
        page.controller.load(text: working, filename: "history.md", url: file)
        func awaitState(_ done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !done() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        awaitState { page.controller.tracked }
        page.controller.toggleHistory()
        awaitState { page.controller.historyCommits.count == 2 && !page.controller.historyLoading }
        expect(page.controller.historyCommits.map(\.subject) == ["Second version", "First version"],
               "history loads newest first with commit metadata", "\(page.controller.historyCommits.map(\.subject)); \(String(decoding: Git.run(["log", "--oneline", "--", "history.md"], in: folder) ?? Data(), as: UTF8.self))")
        let firstCommit = page.controller.historyCommits.last
        expect(firstCommit != nil, "a prior commit is available to select")
        page.controller.selectHistory(firstCommit)
        awaitState { page.controller.headText == first && !page.controller.historyLoading }
        expect(firstCommit != nil && page.controller.selectedBase == firstCommit && page.controller.headText == first && page.controller.reviewEdits.count == 2,
               "picking a commit changes the comparison base")
        let storage = page.view.textStorage ?? NSTextStorage()
        let all = NSRange(location: 0, length: storage.length)
        var removed = false, added = false
        storage.enumerateAttribute(ReviewKey.removed, in: all) { value, range, _ in
            if value != nil, (storage.string as NSString).substring(with: range).contains("Municipal") { removed = true }
        }
        storage.enumerateAttribute(ReviewKey.added, in: all) { value, range, _ in
            if value != nil, (storage.string as NSString).substring(with: range).contains("Tribal") { added = true }
        }
        expect(removed && added, "page history strikes removed words and highlights added words", storage.string)
        page.view.setSelectedRange(NSRange(location: 0, length: 0))
        _ = page.controller.jumpToChange(1)
        _ = page.controller.jumpToChange(1)
        expect(page.controller.selectedReviewEdit == 1, "history arrows and change shortcuts step through the edit detail")
        page.controller.showChanges = false
        page.controller.compareWithHead()
        expect(page.controller.reviewEdits.count == 2, "history keeps its edits when ordinary margin marks are hidden")
        page.controller.showChanges = true
        expect(page.controller.diff.isEmpty, "page history leaves the line Compare pane closed")
        page.controller.toggleDiff()
        expect(page.controller.showDiff && page.controller.diff.contains { $0.text.contains("Municipal") },
               "Source Compare uses the selected version's line diff")
        expect((try? Data(contentsOf: file)) == bytes && page.controller.sourceText == working && page.saved.isEmpty,
               "viewing and navigating history leaves file bytes and editor source unchanged")
        // Another file picked for the tab, one Git doesn't track: the menu can't leave Compare there, so it closes
        // (seen on the test Mac, 2026-12-09: the pane stayed, every line added, with no way out of it).
        let loose = folder.appendingPathComponent("loose.md")
        try? Data("# Loose\n".utf8).write(to: loose)
        page.controller.load(text: "# Loose\n", filename: "loose.md", url: loose)
        awaitState { !page.controller.showDiff }
        expect(!page.controller.tracked && !page.controller.showDiff, "a file Git doesn't track, picked while Compare shows, is shown as a page")
    }

    @MainActor final class Page {
        let controller = PageController()
        let view: HBTextView
        let coordinator: PageRepresentable.Coordinator
        var saved = ""

        init(_ markdown: String) {
            let storage = NSTextStorage()
            let layout = NSLayoutManager()
            storage.addLayoutManager(layout)
            let container = PageColumn(size: NSSize(width: 640, height: CGFloat.greatestFiniteMagnitude))
            layout.addTextContainer(container)
            view = HBTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), textContainer: container)
            view.isRichText = true
            coordinator = PageRepresentable.Coordinator(page: controller)
            view.delegate = coordinator
            controller.attach(view)
            controller.load(text: markdown, filename: "check.md", url: nil)
            controller.onCommit = { [unowned self] in self.saved = $0 }
            controller.setEditing(true)
        }

        /// Types `text` just after the first `needle` on the page, as the keyboard would.
        func type(_ text: Any, after needle: String) {
            let found = (view.string as NSString).range(of: needle)
            precondition(found.location != NSNotFound, "not on the page: \(needle)")
            let caret = NSRange(location: NSMaxRange(found), length: 0)
            view.setSelectedRange(caret)
            view.insertText(text, replacementRange: caret)
        }

        /// Types at the caret.
        func type(_ text: String) {
            view.insertText(text, replacementRange: view.selectedRange())
        }

        /// Presses Return just after `needle`, through the same command the key sends.
        func pressReturn(after needle: String) {
            let found = (view.string as NSString).range(of: needle)
            precondition(found.location != NSNotFound, "not on the page: \(needle)")
            view.setSelectedRange(NSRange(location: NSMaxRange(found), length: 0))
            view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        }
    }

    /// A window's document that saves what the page handed it, as the app's does (`HashbrownDocument.fileWrapper`).
    final class ContentsDocument: NSDocument {
        let contents: DocumentContents
        init(_ contents: DocumentContents) {
            self.contents = contents
            super.init()
        }
        override func data(ofType typeName: String) throws -> Data { contents.data }
    }

    /// `--render file.md out.png [width] [dark] [edit] [caret=words]`: the file as the page draws it, written
    /// as a picture, with no window on screen. For looking at a rendering from the command line
    /// (scripts/render.sh). `edit` draws the page as it is while editing, with its first HTML block's source
    /// open; `caret=words` puts the caret just after those words, which shows the HTML tags of the element there.
    static func render(_ arguments: [String]) -> Bool {
        guard arguments.count >= 2 else { return false }
        let file = URL(fileURLWithPath: arguments[0])
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return false }
        let width = arguments.dropFirst(2).compactMap { Double($0) }.first.map { CGFloat($0) } ?? 900
        let page = Page("")
        page.controller.setEditing(false)
        page.controller.zoomReset()
        if let theme = arguments.first(where: { $0.hasPrefix("theme=") }).map({ String($0.dropFirst(6)) }) {
            // In the run's own settings: a theme with one look is shown whichever page is asked for.
            AppState.shared.lightTheme = theme
            AppState.shared.darkTheme = theme
        }
        page.controller.setTheme(dark: arguments.contains("dark"))
        page.view.textContainerInset = NSSize(width: 64, height: 36)
        page.view.setFrameSize(NSSize(width: width, height: 400))
        page.controller.load(text: text, filename: file.lastPathComponent, url: file)
        guard let layout = page.view.layoutManager, let container = page.view.textContainer else { return false }
        let caret = arguments.first { $0.hasPrefix("caret=") }.map { String($0.dropFirst(6)) }
        if arguments.contains("edit") || caret != nil { page.controller.setEditing(true) }
        if let caret {
            let found = (page.view.string as NSString).range(of: caret)
            if found.location != NSNotFound { page.view.setSelectedRange(NSRange(location: NSMaxRange(found), length: 0)) }
        }
        // Twice: the first drawing puts the widgets on the page, and pictures then give them their heights.
        for pass in 0..<2 {
            if pass == 1, arguments.contains("edit") { page.controller.widgets.liveViews.compactMap { $0 as? HTMLBlockView }.first?.openEditor() }
            layout.ensureLayout(for: container)
            page.view.setFrameSize(NSSize(width: width, height: ceil(layout.usedRect(for: container).height) + 72))
            guard let bitmap = page.view.bitmapImageRepForCachingDisplay(in: page.view.bounds) else { return false }
            page.view.cacheDisplay(in: page.view.bounds, to: bitmap)
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            guard let png = bitmap.representation(using: .png, properties: [:]) else { return false }
            do { try png.write(to: URL(fileURLWithPath: arguments[1])) } catch { return false }
        }
        return true
    }

    /// One tab of Settings, drawn at the Settings window's own size in a window that's never put on screen.
    static func settingsPicture(_ tab: SettingsTab, dark: Bool) -> NSBitmapImageRep? {
        let size = SettingsView.size
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        // The window's own colour under the tab, as a Settings window has: the view alone draws none.
        let backdrop = WindowColorView(frame: NSRect(origin: .zero, size: size))
        let hosting = NSHostingView(rootView: SettingsView(only: tab))
        hosting.frame = backdrop.bounds
        backdrop.addSubview(hosting)
        window.contentView = backdrop
        hosting.layoutSubtreeIfNeeded()
        // A turn of the run loop: SwiftUI settles its layout after the view is in a window.
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = backdrop.bitmapImageRepForCachingDisplay(in: backdrop.bounds) else { return nil }
        backdrop.cacheDisplay(in: backdrop.bounds, to: bitmap)
        return bitmap
    }

    private final class WindowColorView: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor.windowBackgroundColor.setFill()
            bounds.fill()
        }
    }

    /// `--settings folder`: each Settings tab, light and dark, as `settings-<tab>-<light|dark>.png` in the folder.
    static func renderSettings(to folder: String) -> Bool {
        var written = true
        for tab in SettingsTab.allCases {
            for dark in [false, true] {
                let name = "settings-\(tab.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))-\(dark ? "dark" : "light").png"
                guard let png = settingsPicture(tab, dark: dark)?.representation(using: .png, properties: [:]),
                      (try? png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))) != nil else { written = false; continue }
                print(name)
            }
        }
        return renderSpot(to: folder) && written
    }

    /// Offscreen pictures of the polish controls for the owner's review.
    static func polishPictures(to folder: String, factSheet: String) -> Bool {
        let output = URL(fileURLWithPath: folder, isDirectory: true)
        guard let source = try? String(contentsOfFile: factSheet, encoding: .utf8) else { return false }
        try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        func picture(_ name: String, _ view: NSView) -> Bool {
            view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { return false }
            do { try png.write(to: output.appendingPathComponent(name)); print(name); return true }
            catch { return false }
        }
        guard let settings = settingsPicture(.supporter, dark: false),
              let settingsPNG = settings.representation(using: .png, properties: [:]),
              (try? settingsPNG.write(to: output.appendingPathComponent("supporter-hidden.png"))) != nil else { return false }
        print("supporter-hidden.png")
        guard render([factSheet, output.appendingPathComponent("copy-table-fact-sheet.png").path, "900", "dark", "theme=synthwave-84"]),
              render([factSheet, output.appendingPathComponent("table-controls-idle.png").path, "900", "edit", "theme=solar-dusk"]) else { return false }
        let fact = Page(source)
        fact.controller.setEditing(false)
        fact.controller.jumpToHeading(fact.controller.headings.last!.id)
        let sidebar = hosted(SidebarOutline(page: fact.controller).frame(width: 240), dark: false)
        guard picture("outline-sidebar.png", sidebar.backdrop) else { return false }
        let picker = hosted(PaletteView(palette: Palette(page: fact.controller, workspace: .constant(Workspace()), start: .headings)), dark: true)
        guard picture("go-to-heading.png", picker.backdrop) else { return false }

        let json = #"{"result":{"loan/id~1":184.02,"rows":[{"name":"Fact Sheet"}]}}"#
        let html = "<!doctype html><div id='app'></div><script>document.getElementById('app').textContent='loaded'</script>"
        for (name, text, ext) in [("json-fields.png", json, "json"), ("blank-html.png", html, "html")] {
            let host = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: text)),
                                                        fileURL: URL(fileURLWithPath: "/private/tmp/polish.\(ext)")))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                                  styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.contentView = host
            guard picture(name, host) else { return false }
            _ = window
        }
        let changed = Page("# Fact Sheet\n\nAdded amount: $184.02 billion.\n\nRevised note.\n")
        changed.controller.setEditing(false)
        changed.controller.headBlocks = MDDocument.parse("# Fact Sheet\n\nOld amount.\n\nOriginal note.\n").blocks.map { MarkdownSerializer.serialize([$0]) }
        changed.controller.compareWithHead()
        changed.view.layoutManager?.ensureLayout(for: changed.view.textContainer!)
        guard picture("next-change.png", changed.view) else { return false }
        let chrome = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: source)), fileURL: URL(fileURLWithPath: factSheet)))
        let barWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 600),
                                 styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        barWindow.contentView = chrome
        guard picture("top-bar-820.png", chrome) else { return false }
        _ = barWindow
        return true
    }

    /// A view at the size it asks for, with room around it, on the window's own colour, in a window that's
    /// never put on screen. The window comes back too: it has to outlive the look.
    static func hosted<V: View>(_ view: V, dark: Bool, room: CGFloat = 20) -> (window: NSWindow, hosting: NSHostingView<V>, backdrop: NSView) {
        let hosting = NSHostingView(rootView: view)
        let fitting = hosting.fittingSize
        let size = CGSize(width: fitting.width + room * 2, height: fitting.height + room * 2)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let backdrop = WindowColorView(frame: NSRect(origin: .zero, size: size))
        hosting.frame = NSRect(x: room, y: room, width: fitting.width, height: fitting.height)
        backdrop.addSubview(hosting)
        window.contentView = backdrop
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        hosting.layoutSubtreeIfNeeded()
        return (window, hosting, backdrop)
    }

    /// With `--settings folder`: the supporter's spot as the toolbar has it (whole, without its tagline, and
    /// without its tab, as in a window with tabs) and the sheet about it, light and dark, as `spot-….png`.
    /// What a right-click on the spot offers is a menu, and a menu can't be drawn off screen. And what a
    /// new, empty page offers, with recent files and a saved workspace to show, as `start-….png`.
    static func renderSpot(to folder: String) -> Bool {
        var written = true
        var notes = Workspace()
        notes.name = "Site docs"
        notes.add([URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Projects/site")])
        AppState.shared.saveWorkspace(notes)
        var long = Workspace()
        long.name = "Community lending program planning and reporting notes"
        long.add([URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Projects/community-lending")])
        AppState.shared.saveWorkspace(long)
        let recent = ["Projects/site/README.md", "Projects/site/docs/setup.md", "Notes/plan.md", "Projects/app/a-long-guide-to-community-lending-program-reporting.md", "Notes/ideas.md"]
            .map { URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent($0) }
        func write<V: View>(_ name: String, _ made: (window: NSWindow, hosting: NSHostingView<V>, backdrop: NSView)) {
            guard let bitmap = made.backdrop.bitmapImageRepForCachingDisplay(in: made.backdrop.bounds) else { written = false; return }
            made.backdrop.cacheDisplay(in: made.backdrop.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]),
                  (try? png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))) != nil else { written = false; return }
            print(name)
        }
        // No supporter has the spot yet (`Supporter.current` is nil), so its pictures show a made-up one.
        let sample = Supporter(name: "Example Supporter", tagline: "Reach people who write in Markdown",
                               symbol: "building.2.crop.circle.fill", url: URL(string: "https://example.com")!)
        for dark in [false, true] {
            let shade = dark ? "dark" : "light"
            write("spot-whole-\(shade).png", hosted(SupporterPill(supporter: sample, theme: dark ? .dark : .light, compact: false) {}, dark: dark))
            write("spot-narrow-window-\(shade).png", hosted(SupporterPill(supporter: sample, theme: dark ? .dark : .light, compact: true) {}, dark: dark))
            write("spot-sheet-\(shade).png", hosted(SupporterSheet(), dark: dark, room: 0))
            write("edit-bar-\(shade).png", hosted(EditBar(page: Page("Some words.\n").controller), dark: dark))
        }
        // The start page in the themes in use: a page with the pictures' recent files and folders.
        let (light, darkTheme, appearance) = (AppState.shared.lightTheme, AppState.shared.darkTheme, AppState.shared.appearance)
        defer { (AppState.shared.lightTheme, AppState.shared.darkTheme, AppState.shared.appearance) = (light, darkTheme, appearance) }
        let folders = [("Projects/site", 240.0), ("Projects/desk/reports", 3_900.0)].map { (url: URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent($0.0), date: Date().addingTimeInterval(-$0.1)) }
        for (id, dark, name) in [("synthwave-84", true, "start-synthwave-84.png"),
                                 ("everforest", false, "start-everforest-light.png"),
                                 ("solar-dusk", true, "start-solar-dusk.png")] {
            if dark { AppState.shared.darkTheme = id } else { AppState.shared.lightTheme = id }
            AppState.shared.appearance = dark ? .dark : .paper
            write(name, hosted(StartPane(recent: recent, folders: folders), dark: dark, room: 0))
        }
        return written
    }

    /// The start page's recent files: the ones File → Open Recent has that are still there, newest first,
    /// and no more than the page has room for.
    static func checkStartPane() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hashbrown-recent-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = (1...7).map { folder.appendingPathComponent("note-\($0).md") }
        for file in files where file != files[1] { try? Data().write(to: file) }
        expect(StartPane.recent(files) == [files[0], files[2], files[3], files[4], files[5]], "a new page lists the five newest recent files that are still there",
               "\(StartPane.recent(files).map(\.lastPathComponent))")
        expect(StartPane.recent([]).isEmpty && StartPane.recent([files[1]]).isEmpty, "and none when there are none, or none are left")

        // The Dock menu has the same files: not the ones that have gone.
        let source = StartPane.recentFiles
        defer { StartPane.recentFiles = source }
        var asked = 0
        StartPane.recentFiles = { asked += 1; return files }
        let dock = AppDelegate().applicationDockMenu(NSApp)?.items.map(\.title) ?? []
        expect(dock.contains("note-1.md") && dock.contains("note-7.md") && !dock.contains("note-2.md"), "the Dock menu leaves out a recent file that has gone", "\(dock)")

        // The start page reads the list again when Hashbrown, or a window, comes to the front: a file opened
        // or deleted since the page was drawn is then on it, or off it.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
        let hosting = NSHostingView(rootView: StartPane())
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let before = asked
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        expect(before > 1 && asked > before, "the start page reads the recent files again when Hashbrown comes to the front", "asked \(before) times, then \(asked)")
        window.contentView = nil
    }

    /// Settings › Appearance, the Paint Box: every theme has one paint, named for VoiceOver; each page's tray
    /// holds every theme once, its own look first; a pick goes to the page chosen, a one-look theme too; typing
    /// a name finds its paint; and View › Theme's recent themes are the last five picked. (That the tab fits
    /// the window, light and dark, is `checkSettings`'s, which draws every tab.)
    static func checkPaintBox() {
        let ids = Set(HBTheme.all.map(\.id))
        expect(ThemePair.all.count == ids.count && Set(ThemePair.all.map(\.id)) == ids, "every theme has one paint",
               "\(ThemePair.all.count) paints for \(ids.count) themes")
        for dark in [false, true] {
            let (own, other) = ThemePair.forPage(dark: dark)
            let all = own + other
            expect(all.count == ids.count && Set(all.map(\.id)) == ids && own.allSatisfy { $0.has(dark: dark) } && !own.isEmpty,
                   "the \(dark ? "dark" : "light") page's tray holds every theme once, its own look first", "\(own.count) + \(other.count)")
        }
        let spoken = ThemePair.all.map(\.spoken)
        expect(Set(spoken).count == spoken.count && spoken.allSatisfy { $0.hasSuffix("light and dark") || $0.hasSuffix("light only") || $0.hasSuffix("dark only") },
               "every paint has a name of its own for VoiceOver, with the looks it has", "\(spoken.prefix(3))")
        expect(ThemePair.jump("nor", in: ThemePair.byHue)?.id == "nord" && ThemePair.jump("SYNTH", in: ThemePair.byHue)?.id == "synthwave-84"
               && ThemePair.jump("zzz", in: ThemePair.byHue) == nil, "typing a name finds its paint",
               "\(String(describing: ThemePair.jump("nor", in: ThemePair.byHue)?.id))")

        let app = AppState.shared
        let (light, dark) = (app.lightTheme, app.darkTheme)
        defer { app.lightTheme = light; app.darkTheme = dark }
        if let synthwave = ThemePair.named("synthwave-84") { PaintBox.choose(synthwave, forDark: false) }
        expect(app.lightTheme == "synthwave-84" && app.theme(dark: false).isDark, "a dark-only paint picked for the light page is that page's theme",
               app.lightTheme)
        for id in ["github", "dracula", "nord", "everforest", "tokyo-night", "github"] {
            if let pair = ThemePair.named(id) { PaintBox.choose(pair, forDark: true) }
        }
        expect(app.darkTheme == "github" && app.recentThemes == ["github", "tokyo-night", "everforest", "nord", "dracula"],
               "View › Theme's recent themes are the last five picked, newest first", "\(app.recentThemes)")
    }

    /// @ in Edit: at the start of a word it lists this file's headings and the window's files, typing narrows
    /// them, and picking one writes a plain relative Markdown link, one undo step. Inside a word (an email
    /// address) it's just an @.
    static func checkAtLinks() {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("hashbrown-at-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        try? fm.createDirectory(at: folder.appendingPathComponent("docs"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let notes = folder.appendingPathComponent("notes.md")
        let source = "# Notes\n\n## Set up\n\nSee here.\n\nWrite to me.\n"
        try? source.write(to: notes, atomically: true, encoding: .utf8)
        try? "# Setup\n".write(to: folder.appendingPathComponent("docs/set up.md"), atomically: true, encoding: .utf8)
        // Long enough to wrap on the page.
        let deep = "docs/" + String(repeating: "a-folder-with-a-long-name-", count: 6) + "for-the-check"
        try? fm.createDirectory(at: folder.appendingPathComponent(deep), withIntermediateDirectories: true)
        try? "# Deep\n".write(to: folder.appendingPathComponent(deep + "/deep.md"), atomically: true, encoding: .utf8)
        try? "# Last\n".write(to: folder.appendingPathComponent("zdocs.md"), atomically: true, encoding: .utf8)
        let page = Page(source)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        window.makeFirstResponder(page.view)
        defer { window.contentView = nil }
        page.controller.load(text: source, filename: "notes.md", url: notes)
        page.controller.setEditing(true)
        page.controller.workspaceFolders = [folder]
        // As the window's sidebar has it listed.
        FolderTrees.shared.show(folder)
        let listed = Date().addingTimeInterval(3)
        while FolderTrees.shared.trees[folder] == nil && Date() < listed { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        defer { FolderTrees.shared.forget(folder) }
        guard let undo = page.view.undoManager else { return expect(false, "the page has an undo manager in its window") }
        undo.groupsByEvent = false

        // A key at a time, as typing sends them.
        func keys(_ text: String, after needle: String? = nil) {
            if let needle { page.view.setSelectedRange(NSRange(location: NSMaxRange((page.view.string as NSString).range(of: needle)), length: 0)) }
            for character in text { page.type(String(character)) }
        }
        undo.beginUndoGrouping()
        keys(" @", after: "See here.")
        let list = page.controller.slashList
        let titles = list?.commands.map(\.title) ?? []
        expect(list?.isHidden == false && titles.contains("Set up") && titles.contains("set up.md"), "@ at the start of a word lists the headings and the window's files", "\(titles)")
        expect(list?.commands.first { $0.title == "set up.md" }?.detail == "docs", "a file's row is its name, then its folder: a long path cut the name off")
        keys("set")
        expect(page.controller.slashList?.commands.map(\.title) == ["Set up", "set up.md", "Create “set.md”"], "typing narrows them", "\(page.controller.slashList?.commands.map(\.title) ?? [])")
        page.controller.slashList?.selected = 1
        _ = page.controller.slashKey(#selector(NSResponder.insertNewline(_:)))
        undo.endUndoGrouping()
        expectSaved(page, source.replacingOccurrences(of: "See here.", with: "See here. [set up](docs/set%20up.md)"), "picking a file writes a plain relative link")
        undo.undo()
        expectSaved(page, source, "and Undo takes the link and the @ away")
        undo.groupsByEvent = true

        keys(" @set", after: "Write to me.")
        _ = page.controller.slashKey(#selector(NSResponder.insertNewline(_:)))
        expectSaved(page, source.replacingOccurrences(of: "Write to me.", with: "Write to me. [Set up](#set-up)"), "picking a heading links to it in this file")

        keys(" me@example.com", after: "Write to me. [Set up](#set-up)")
        expect(page.controller.slashStart == nil && page.controller.slashList == nil, "an @ inside a word, as in an email address, opens nothing")

        // The owner typed a path of 41 characters and the list went (2026-12-09).
        keys(" @" + deep + "/de", after: "example.com")
        expect(page.controller.slashList?.isHidden == false && page.controller.slashList?.commands.map(\.title) == ["deep.md", "Create “\(deep)/de.md”"],
               "a long path typed after the @ keeps the list open", "\(page.controller.slashList?.commands.map(\.title) ?? [])")
        if let list = page.controller.slashList, let layout = page.view.layoutManager, let container = page.view.textContainer {
            func line(of character: Int) -> NSRect {
                layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: NSRange(location: character, length: 1), actualCharacterRange: nil), in: container)
                    .offsetBy(dx: 0, dy: page.view.textContainerOrigin.y)
            }
            let caret = page.view.selectedRange().location
            let (first, last) = (line(of: caret - deep.count - 4), line(of: caret - 1))
            expect(last.minY > first.minY && list.frame.minY >= last.maxY, "and is under the last line of a path that wraps, not over it",
                   "@ at \(first.minY), caret's line to \(last.maxY), list from \(list.frame.minY)")
        }
        _ = page.controller.slashKey(#selector(NSResponder.cancelOperation(_:)))
        keys(" @" + folder.path + "/zd", after: deep + "/de")
        expect(page.controller.slashList?.commands.map(\.title) == ["zdocs.md"], "a path typed from the root finds its file too",
               "\(page.controller.slashList?.commands.map(\.title) ?? [])")
        _ = page.controller.slashKey(#selector(NSResponder.cancelOperation(_:)))
        keys(" @docs", after: folder.path + "/zd")
        let ranked = page.controller.slashList?.commands.map(\.title) ?? []
        expect(ranked.first == "zdocs.md" && ranked.last == "Create “docs.md”" && Set(ranked.dropLast()) == ["zdocs.md", "deep.md", "set up.md"], "a name with what was typed comes before a path with it", "\(ranked)")
        _ = page.controller.slashKey(#selector(NSResponder.cancelOperation(_:)))
        // A name or a folder with a space in it: the list closed at the space (the review, 2026-12-09).
        keys(" @set u", after: "@docs")
        expect(page.controller.slashList?.isHidden == false && page.controller.slashList?.commands.map(\.title).contains("set up.md") == true,
               "a space doesn't close the @ list while a file still has what's typed", "\(page.controller.slashList?.commands.map(\.title) ?? [])")
        keys("x")
        expect(page.controller.slashStart == nil, "and the list closes once nothing has it: the words are only words")
        keys(" @zdocs then", after: "@set ux")
        expect(page.controller.slashStart == nil, "as it does after a name that no longer matches with the space")
        let long = SlashList.share(title: 362, detail: 120, room: 290, twin: true)
        expect(long.detail >= 90 && long.title + 8 + long.detail <= 290, "a long name another row has too leaves its folder room in the @ list: the two read the same", "\(long)")
        let short = SlashList.share(title: 60, detail: 300, room: 290, twin: false)
        expect(short.title == 60 && short.detail == 222, "and a short name leaves its folder all the rest", "\(short)")
        expect(SlashList.share(title: 362, detail: nil, room: 290, twin: false) == (290, 0), "a row with no folder is all name")
        // The folder's room came out of names that fit: two that differ only at their end, "… - V1.md" and
        // "… - V2.md" in one folder, were cut before it and read the same (the second review, 2026-12-09).
        let fits = [SlashList.share(title: 250, detail: 120, room: 290, twin: true), SlashList.share(title: 280, detail: 120, room: 290, twin: true)]
        expect(fits[0].title == 250 && fits[1].title == 280 && fits.allSatisfy { $0.title + ($0.detail > 0 ? 8 + $0.detail : 0) <= 290 },
               "a name that fits its row is never cut to make room for its folder", "\(fits)")
        page.controller.load(text: "Before.\n\n```\nlet a = 1\n```\n\nTry `this` out.\n", filename: "notes.md", url: notes)
        page.controller.setEditing(true)
        keys(" @", after: "let a = 1")
        expect(page.controller.slashList?.isHidden != false, "an @ in a code block is only an @")
        keys(" @", after: "thi")
        expect(page.controller.slashList?.isHidden != false, "and so is one in code inside a sentence")
        keys(" @", after: "Before.")
        expect(page.controller.slashList?.isHidden == false, "while one in the words beside them still lists")
        _ = page.controller.slashKey(#selector(NSResponder.cancelOperation(_:)))
    }

    /// @ create-and-link: on a saved page, offers "Create “<name>.md”" (with folder when a path is typed)
    /// as the last row when no file has that exact name; picking it makes the file beside this page and inserts
    /// the link in one undo step (undo removes the link while the file stays); invalid names write nothing and
    /// explain why in the list; unsaved pages never offer Create.
    static func checkAtCreateAndLink() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("hashbrown-at-create-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        let folder = root.appendingPathComponent("notes", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let notes = folder.appendingPathComponent("notes.md")
        let existing = folder.appendingPathComponent("existing.md")
        let start = "See .\n"
        try? start.write(to: notes, atomically: true, encoding: .utf8)
        try? "# Existing\n".write(to: existing, atomically: true, encoding: .utf8)

        let page = Page(start)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        window.makeFirstResponder(page.view)
        defer { window.contentView = nil }
        page.controller.load(text: start, filename: "notes.md", url: notes)
        page.controller.setEditing(true)
        page.controller.workspaceFolders = [folder]
        FolderTrees.shared.show(folder)
        let wait = Date().addingTimeInterval(3)
        while FolderTrees.shared.trees[folder] == nil && Date() < wait { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        defer { FolderTrees.shared.forget(folder) }
        guard let undo = page.view.undoManager else { return expect(false, "create-and-link page has an undo manager") }

        func keys(_ text: String, after needle: String? = nil) {
            if let needle { page.view.setSelectedRange(NSRange(location: NSMaxRange((page.view.string as NSString).range(of: needle)), length: 0)) }
            for ch in text { page.type(String(ch)) }
        }

        // Exact file name match -> no Create row; partial match -> Create is the last row.
        keys("@existing", after: "See ")
        let exactTitles = page.controller.slashList?.commands.map(\.title) ?? []
        expect(exactTitles == ["existing.md"], "@ does not offer Create when a file already has that exact name", "\(exactTitles)")
        keys(".md")
        let exactWithExt = page.controller.slashList?.commands.map(\.title) ?? []
        expect(exactWithExt == ["existing.md"], "nor when typed with .md", "\(exactWithExt)")
        _ = page.controller.slashKey(#selector(NSResponder.cancelOperation(_:)))

        page.controller.load(text: start, filename: "notes.md", url: notes)
        page.controller.setEditing(true)
        keys("@exis", after: "See ")
        let partialTitles = page.controller.slashList?.commands.map(\.title) ?? []
        expect(partialTitles == ["existing.md", "Create “exis.md”"],
               "@ puts Create “<name>.md” as the last row when no file has that exact name", "\(partialTitles)")
        _ = page.controller.slashKey(#selector(NSResponder.cancelOperation(_:)))

        // Plain @mention followed by Return or Tab when nothing matches leaves the text alone and creates no file.
        page.controller.load(text: "Reviewed by .\n", filename: "notes.md", url: notes)
        page.controller.setEditing(true)
        keys("@dana", after: "Reviewed by ")
        let handledReturn = page.controller.slashKey(#selector(NSResponder.insertNewline(_:)))
        let dana = folder.appendingPathComponent("dana.md")
        expect(!handledReturn && !fm.fileExists(atPath: dana.path) && page.controller.slashList == nil,
               "Return after an unmatched @mention closes the list without creating a file",
               "handled=\(handledReturn), exists=\(fm.fileExists(atPath: dana.path))")

        page.controller.load(text: "cc .\n", filename: "notes.md", url: notes)
        page.controller.setEditing(true)
        keys("@team.", after: "cc ")
        let handledTab = page.controller.slashKey(#selector(NSResponder.insertTab(_:)))
        let teamDot = folder.appendingPathComponent("team..md")
        expect(!handledTab && !fm.fileExists(atPath: teamDot.path) && page.controller.slashList == nil,
               "Tab after an unmatched @mention leaves the text alone and creates no file",
               "handled=\(handledTab), exists=\(fm.fileExists(atPath: teamDot.path))")

        // Names with dots (versions, dates) still offer and create .md files.
        page.controller.load(text: start, filename: "notes.md", url: notes)
        page.controller.setEditing(true)
        keys("@v1.2", after: "See ")
        let versionTitles = page.controller.slashList?.commands.map(\.title) ?? []
        expect(versionTitles == ["Create “v1.2.md”"], "@ adds .md to a version name with a dot", "\(versionTitles)")
        _ = page.controller.slashKey(#selector(NSResponder.cancelOperation(_:)))

        page.controller.load(text: start, filename: "notes.md", url: notes)
        page.controller.setEditing(true)
        keys("@meeting-12.09", after: "See ")
        let dateTitles = page.controller.slashList?.commands.map(\.title) ?? []
        expect(dateTitles == ["Create “meeting-12.09.md”"], "@ adds .md to a date name with a dot", "\(dateTitles)")
        _ = page.controller.slashKey(#selector(NSResponder.moveDown(_:)))
        _ = page.controller.slashKey(#selector(NSResponder.insertNewline(_:)))
        let dateFile = folder.appendingPathComponent("meeting-12.09.md")
        expect(fm.fileExists(atPath: dateFile.path) && page.saved == "See [meeting-12.09](meeting-12.09.md).\n",
               "picking a dotted name with ↓ then Return creates a .md file and links to it",
               "exists=\(fm.fileExists(atPath: dateFile.path)), saved=\(page.saved.debugDescription)")

        // Create with a subfolder path (chosen explicitly with ↓ then Return), insert relative link, keep page open and caret after link, and one Undo removes link while file stays.
        page.controller.load(text: start, filename: "notes.md", url: notes)
        page.controller.setEditing(true)
        undo.removeAllActions()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        keys("@drafts/new-idea", after: "See ")
        undo.endUndoGrouping()
        let pathTitles = page.controller.slashList?.commands.map(\.title) ?? []
        expect(pathTitles == ["Create “drafts/new-idea.md”"],
               "@ offers Create with the folder too when a path was typed", "\(pathTitles)")
        _ = page.controller.slashKey(#selector(NSResponder.moveDown(_:)))
        _ = page.controller.slashKey(#selector(NSResponder.insertNewline(_:)))
        let created = folder.appendingPathComponent("drafts/new-idea.md")
        let caretAfter = NSMaxRange((page.view.string as NSString).range(of: "new-idea"))
        expect(fm.fileExists(atPath: created.path) && (try? Data(contentsOf: created))?.isEmpty == true,
               "picking Create makes the file beside this page (and its folder)", "\(created.path)")
        expectSaved(page, "See [new-idea](drafts/new-idea.md).\n", "and writes the relative Markdown link")
        expect(page.controller.fileURL == notes && page.view.selectedRange().location == caretAfter,
               "the page stays open and keeps the caret right after the link",
               "file=\(page.controller.fileURL?.lastPathComponent ?? "nil"), caret=\(page.view.selectedRange().location) vs \(caretAfter)")
        undo.undo()
        expect(!page.saved.contains("[new-idea](drafts/new-idea.md)") && fm.fileExists(atPath: created.path),
               "one Undo removes the link while the created file stays on disk",
               "saved=\(page.saved.debugDescription), exists=\(fm.fileExists(atPath: created.path))")
        undo.groupsByEvent = true

        // Clicking Create directly (even when unselected) creates and links immediately.
        page.controller.load(text: start, filename: "notes.md", url: notes)
        page.controller.setEditing(true)
        keys("@clicked-note", after: "See ")
        page.controller.slashList?.onPick?(0)
        let clickedFile = folder.appendingPathComponent("clicked-note.md")
        expect(fm.fileExists(atPath: clickedFile.path) && page.saved == "See [clicked-note](clicked-note.md).\n",
               "clicking Create creates the file and inserts the link without needing an arrow key first",
               "exists=\(fm.fileExists(atPath: clickedFile.path)), saved=\(page.saved.debugDescription)")

        // Invalid name (leads outside the folder): writes nothing, creates no file, and the list says why.
        page.controller.load(text: start, filename: "notes.md", url: notes)
        page.controller.setEditing(true)
        keys("@../out", after: "See ")
        let beforeBad = page.saved
        let badTitles = page.controller.slashList?.commands.map(\.title) ?? []
        expect(badTitles == ["Create “../out.md”"], "an invalid name still shows its Create row before attempting creation", "\(badTitles)")
        _ = page.controller.slashKey(#selector(NSResponder.moveDown(_:)))
        _ = page.controller.slashKey(#selector(NSResponder.insertNewline(_:)))
        let outside = root.appendingPathComponent("out.md")
        let errorRow = page.controller.slashList?.commands.first?.title ?? ""
        expect(page.saved == beforeBad && !fm.fileExists(atPath: outside.path)
               && page.controller.slashList?.isHidden == false && errorRow.lowercased().contains("invalid"),
               "when the file can't be made, nothing is written and the list says why",
               "saved=\(page.saved.debugDescription), outside=\(fm.fileExists(atPath: outside.path)), errorRow=\(errorRow)")
        _ = page.controller.slashKey(#selector(NSResponder.cancelOperation(_:)))

        // Unsaved page (no fileURL yet): never offers Create.
        page.controller.load(text: start, filename: nil, url: nil)
        page.controller.setEditing(true)
        keys("@brandnew", after: "See ")
        expect(page.controller.slashList?.isHidden != false, "on a page with no file yet, @ never offers Create",
               "\(page.controller.slashList?.commands.map(\.title) ?? [])")
        _ = page.controller.slashKey(#selector(NSResponder.cancelOperation(_:)))
    }

    /// The command palette, driven as its keys drive it: typing narrows the commands; a row with › opens its
    /// step (↩ or →) and Esc comes back; Change Theme tries each theme on this page as the selection moves,
    /// puts the old one back on Esc and keeps the new one on ↩; ⌃⌘O's headings jump; Zoom, Show in Sidebar's
    /// ticks (which stay open), Save Workspace's name, and Search in Folder's lines, which open at their line.
    static func checkPaletteTypography() {
        let app = AppState.shared
        let old = app.typography, oldMode = app.appearance
        defer { app.typography = old; app.appearance = oldMode }
        app.typography = Typography()
        let source = "## Title\n\nText with **bold** and *italic*.\n"
        let page = Page(source)
        func command(_ query: String) -> Palette {
            let menu = Palette(page: page.controller, workspace: .constant(Workspace()))
            menu.query = query
            expect(!menu.rows.isEmpty, "the palette finds \(query)")
            menu.submit()
            return menu
        }
        func pick(_ menu: Palette, _ name: String) {
            menu.query = name
            guard let index = menu.rows.firstIndex(where: { $0.title == name }) else {
                return expect(false, "the palette offers \(name) in \(menu.step)")
            }
            menu.selected = index
            menu.submit()
        }
        let fonts = command("body font")
        expect(fonts.step == .font(\.text) && fonts.rows.first?.ticked == true, "page fonts open on Default")
        fonts.query = "georgia"
        fonts.back()
        expect(fonts.step == .commands && app.typography == Typography(), "Esc leaves the page font alone")
        var closed = false
        fonts.onClose = { closed = true }
        fonts.query = "page font"
        expect(fonts.goIn(), "right arrow opens page fonts")
        pick(fonts, "Georgia")
        let again = command("page font")
        expect(closed && again.rows[again.selected].title == "Georgia" && again.rows[again.selected].ticked == true,
               "Return saves the page font and opens on it next time")
        let code = command("code font")
        expect(!code.rows.contains { $0.title == "Georgia" }, "code offers fixed pitch fonts only")
        pick(code, "Menlo")
        pick(command("tabs font"), "Helvetica")
        let heading = command("heading font")
        pick(heading, "Heading 2")
        pick(heading, "Helvetica")
        let colors = command("heading color")
        pick(colors, "Heading 2")
        pick(colors, "Accent")
        pick(command("font size"), "19 pt")
        pick(command("line spacing"), "8 pt")
        pick(command("reading width"), "540 pt")
        pick(command("editing width"), "440 pt")
        pick(command("alignment"), "Left")
        pick(command("line numbers"), "Relative")
        pick(command("note covers"), "Pinned")
        _ = command("indent sections")
        pick(command("indent width"), "4")
        let style = Typography.load(from: .hashbrown)
        expect(style.text == "Georgia" && style.mono == "Menlo" && style.interface == "Helvetica" &&
               style.headings[1].family == "Helvetica" && style.headings[1].ink == .accent && style.headings[0] == .init(),
               "font choices and heading overrides persist independently")
        expect(style.size == 19 && style.spacing == 8 && style.readingWidth == 540 && style.editingWidth == 440 &&
               style.leftAligned && style.lineNumbers == .relative && style.covers == .pinned && style.indentSections && style.indentWidth == 4,
               "the layout choices use the same settings as Typography")
        page.controller.rebuild(keepUndo: true)
        expect(page.saved.isEmpty && page.controller.sourceText == source, "applying the palette choices does not commit an edit")
        page.type("!", after: "italic.")
        expectSaved(page, source.replacingOccurrences(of: "*italic*.", with: "*italic*.!"), "typing with the new fonts preserves the original Markdown")
        pick(again, "Default")
        expect(app.typography.text.isEmpty && app.typography.mono == "Menlo", "Default resets just one font")
        pick(command("dark mode"), "Dark")
        expect(app.appearance == .dark, "Dark mode changes the appearance")
    }

    static func checkPalette() {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("hashbrown-palette-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        try? "# Plan\n\nThe needle is here.\n".write(to: folder.appendingPathComponent("plan.md"), atomically: true, encoding: .utf8)
        try? fm.createDirectory(at: folder.appendingPathComponent("build"), withIntermediateDirectories: true)
        var space = Workspace()
        space.folders = [folder]
        space.hidden = [folder.appendingPathComponent("build")]
        let workspace = Binding(get: { space }, set: { space = $0 })
        let page = Page("# Toolbar review\n\nWords.\n\n## Cause\n\nMore.\n\n## Fix\n\nEnd.\n")
        let controller = page.controller
        var opened: [(URL, Anchor?)] = []
        controller.openFile = { url, anchor, _ in opened.append((url, anchor)) }
        var closed = 0
        func palette(_ start: Palette.Step) -> Palette {
            let made = Palette(page: controller, workspace: workspace, start: start)
            made.onClose = { closed += 1 }
            return made
        }

        let commands = palette(.commands)
        expect(commands.rows.first?.title == "Change Theme" && commands.rows.first?.opens == .themes
               && commands.rows.contains { $0.title == "Find in This File…" && $0.opens == nil },
               "the palette lists the commands, Change Theme first with a next step", "\(commands.rows.map(\.title))")
        commands.query = "check link"
        expect(commands.rows.map(\.title) == ["Check Links…"], "typing narrows them", "\(commands.rows.map(\.title))")
        let slot = AppState.shared.showsDark
        controller.setTheme(dark: slot)
        let before = controller.theme
        commands.query = "theme"
        commands.submit()
        let (light, dark) = (AppState.shared.lightTheme, AppState.shared.darkTheme)
        defer { AppState.shared.lightTheme = light; AppState.shared.darkTheme = dark }
        expect(controller.theme == before, "entering Change Theme leaves the current page colors in place")
        expect(commands.step == .themes && commands.query.isEmpty && commands.rows[commands.selected].ticked == true,
               "↩ on Change Theme opens the themes, on the one in use", "\(commands.step)")
        commands.move(1)
        let tried = controller.theme
        expect(tried != before && AppState.shared.lightTheme == light && AppState.shared.darkTheme == dark,
               "moving tries the next theme on this page, and changes no setting", "\(tried.id)")
        commands.back()
        expect(commands.step == .commands && controller.theme == before && closed == 0, "Esc puts the theme back and comes back a step")
        commands.query = "theme"
        expect(commands.goIn() && commands.step == .themes, "→ opens the step too")
        commands.move(1)
        let kept = controller.theme
        commands.submit()
        expect(AppState.shared.theme(dark: slot).id == kept.id && closed == 1, "↩ keeps the theme tried, and closes", "\(kept.id)")

        let headings = palette(.headings)
        let fix = controller.headings.last
        headings.query = "fix"
        headings.submit()
        expect(controller.currentHeading == fix?.id && closed == 2, "⌃⌘O's headings jump to the one picked")

        let zoom = palette(.zoom)
        zoom.selected = Palette.zoomLevels.firstIndex(of: 125) ?? 0
        zoom.submit()
        expect(controller.zoomPercent == 125, "Zoom › 125% zooms there", "\(controller.zoomPercent)%")
        controller.zoomReset()

        let sidebar = palette(.sidebar)
        expect(sidebar.rows.map(\.title) == ["JSON Files", "HTML Files", "build"], "Show in Sidebar offers JSON, HTML and the hidden folders", "\(sidebar.rows.map(\.title))")
        sidebar.submit()
        sidebar.selected = 2
        sidebar.submit()
        expect(space.includeJSON && space.hidden.isEmpty && sidebar.step == .sidebar && closed == 3 && sidebar.rows.first?.ticked == true,
               "its ticks change the window's sidebar and the palette stays open for the next", "json \(space.includeJSON), hidden \(space.hidden)")

        let save = palette(.saveWorkspace)
        expect(!save.query.isEmpty && save.suggestion == NSRange(location: 0, length: (save.query as NSString).length),
               "Save Workspace… selects the suggested name, so typing replaces it", "\(save.query) \(String(describing: save.suggestion))")
        controller.fileURL = folder.appendingPathComponent("plan.md")
        let rename = palette(.rename)
        expect(rename.query == "plan.md" && rename.suggestion == NSRange(location: 0, length: 4),
               "Rename File… selects the name up to its extension", "\(rename.query) \(String(describing: rename.suggestion))")
        controller.fileURL = nil
        let savedBefore = AppState.shared.workspaces
        save.query = "Palette notes"
        save.submit()
        expect(space.name == "Palette notes" && AppState.shared.workspaces.contains { $0.name == "Palette notes" },
               "Save Workspace… saves the window's folders under the name typed", "\(String(describing: space.name))")
        let found = palette(.commands)
        found.query = "workspace"
        expect(Set(["Save Workspace…", "New Workspace…", "Open Workspace “Palette notes”"]).isSubset(of: found.rows.map(\.title)),
               "\"workspace\" finds New Workspace… and each saved workspace by its name", "\(found.rows.map(\.title))")
        if !savedBefore.contains(where: { $0.name == "Palette notes" }) { AppState.shared.deleteWorkspace(named: "Palette notes") }

        let search = palette(.search)
        search.query = "needle"
        let end = Date().addingTimeInterval(3)
        while search.rows.isEmpty && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        expect(search.rows.first?.title == "The needle is here." && search.rows.first?.detail == "plan.md · line 3",
               "Search in Folder lists each line that holds the words, with its file and line", "\(search.rows.map(\.title))")
        search.submit()
        if case .line(let line)? = opened.last?.1 {
            expect(opened.last?.0.lastPathComponent == "plan.md" && line == 3, "and ↩ opens the file at that line")
        } else {
            expect(false, "and ↩ opens the file at that line", "\(opened)")
        }
    }

    /// Find floats over the page's corner: the page stays where it is as the bar comes and goes. A jump (here to a
    /// heading) marks its place for a moment in the theme's find colour, not the system's yellow indicator, and
    /// Find's own marks come back where that covered them.
    static func checkFindFloats() {
        let hosting = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "# Toolbar review\n\nThe toolbar loop.\n\n## Fix\n\nWords.\n")), fileURL: nil))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 900, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = hosting
        finishQueuedWork()
        func pageText(_ view: NSView) -> HBTextView? { (view as? HBTextView) ?? view.subviews.lazy.compactMap(pageText).first }
        guard let text = pageText(hosting), let page = (text.delegate as? PageRepresentable.Coordinator)?.page,
              let scroll = text.enclosingScrollView else { return expect(false, "the document window has its page") }
        page.setEditing(false)
        finishQueuedWork()
        let before = scroll.convert(scroll.bounds, to: nil)
        page.showFindBar()
        page.query = "toolbar"
        page.refreshFind()
        finishQueuedWork()
        let after = scroll.convert(scroll.bounds, to: nil)
        expect(page.showFind && page.findCount == 2 && after == before, "the Find bar floats: the page stays where it was", "\(before) → \(after)")

        let layout = text.layoutManager!
        func background(_ range: NSRange) -> NSColor? { layout.temporaryAttribute(.backgroundColor, atCharacterIndex: range.location, effectiveRange: nil) as? NSColor }
        let heading = (text.string as NSString).range(of: "Fix")
        let firstHit = (text.string as NSString).range(of: "Toolbar")
        guard let fix = page.headings.last else { return expect(false, "the page has its headings") }
        page.jumpToHeading(fix.id)
        expect(background(heading) == page.theme.findCurrent, "a jump to a heading marks it in the theme's find colour", "\(String(describing: background(heading)))")
        page.flash(firstHit)
        RunLoop.main.run(until: Date().addingTimeInterval(PageController.flashTime + 0.3))
        expect(background(heading) == nil && background(firstHit) == page.theme.findCurrent,
               "for a moment: then the heading is plain again, and the current match is Find's again",
               "\(String(describing: background(heading))), \(String(describing: background(firstHit)))")
        page.closeFind()
        window.contentView = nil
        window.toolbar = nil
    }

    /// The toolbar's pill: Edit, Markdown Beside the Page and Changes, each by its own name, whatever is on
    /// filled with the theme's primary, and each press going to the page, as the toolbar holds it.
    static func checkViewPill() {
        // Without Rex, so the pill is the same on every Mac; the chat's button is in checkSendToAgent.
        let rex = Rex.path
        Rex.path = nil
        defer { Rex.path = rex }
        let page = Page("# Notes\n\nWords.\n")
        page.controller.setEditing(false)
        let hosting = NSHostingView(rootView: ViewPillItem(page: page.controller))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 300, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        finishQueuedWork()
        func find(_ view: NSView) -> ViewPill? { (view as? ViewPill) ?? view.subviews.lazy.compactMap(find).first }
        guard let pill = find(hosting) else { return expect(false, "the toolbar's pill is an AppKit view of its own") }
        func names() -> [String] { accessibilityTree(pill).filter { $0.role == NSAccessibility.Role.checkBox.rawValue }.map(\.label) }
        // On is the icon in the theme's colour and nothing behind it (the owner, 2026-12-08: "Only the icon color should change").
        func lit() -> [Bool] { [pill.edit, pill.source, pill.changes].map { $0.state == .on && $0.contentTintColor == BarWash.lit(page.controller.theme) } }
        expect(names() == ["Edit", "Markdown Beside the Page", "Changes"], "the pill's three buttons are named for what they do", "\(accessibilityTree(pill))")
        expect(lit() == [false, false, false], "with nothing on, no icon is in the theme's colour", "\(lit())")
        expect(pill.source.isEnabled && !pill.changes.isEnabled, "Changes is dimmed for a file with no committed version", "")
        // The symbols come coloured, not as templates: in the toolbar's glass a template was drawn the grey of a
        // dimmed control (seen on m1), so Edit and Beside the Page looked switched off.
        expect([pill.edit, pill.source, pill.changes].allSatisfy { $0.image?.isTemplate == false }, "the pill's symbols are drawn in their own colours, not as templates")

        pill.edit.performClick(nil)
        finishQueuedWork()
        pill.source.performClick(nil)
        finishQueuedWork()
        expect(page.controller.editing && page.controller.showSource, "pressing Edit and Beside the Page turns them on in the page")
        // Read out with its key, as the other two are (m1's accessibility tree had no help on Edit).
        expect(pill.edit.accessibilityHelp() == "Stop editing (⌘E)", "Edit's help says what it does and its key", "\(String(describing: pill.edit.accessibilityHelp()))")
        expect(lit() == [true, true, false], "and draws both icons in the theme's colour", "\(lit())")
        expect([pill.edit, pill.source, pill.changes].allSatisfy { $0.layer?.backgroundColor == nil }, "with nothing filled in behind them")

        page.controller.tracked = true
        page.controller.changeCount = 3
        finishQueuedWork()
        expect(pill.changes.isEnabled && names().last == "3 Changed" && pill.changes.title == "3",
               "a tracked file's Changes shows its count, and is read as it", "\(names()), \(pill.changes.title)")
        pill.edit.performClick(nil)
        finishQueuedWork()
        expect(!page.controller.editing && lit() == [false, true, false], "pressing Edit again turns it off, and only it", "\(lit())")

        page.controller.load(text: "{\"a\": 1}\n", filename: "data.json", url: nil)
        finishQueuedWork()
        expect(names().first == "Read Only" && pill.edit.toolTip?.hasPrefix("JSON opens read-only") == true && !pill.source.isEnabled,
               "a JSON file has Read Only in Edit's place, saying why, and no Markdown to show beside it", "\(names()), \(pill.edit.toolTip ?? "")")
        pill.edit.performClick(nil)
        finishQueuedWork()
        expect(!page.controller.editing && pill.edit.state == .off, "and pressing it explains, without editing", "")
        window.contentView = nil
    }

    /// The start page is a window of its own, which a file opening closes; it lists recent folders (still
    /// there, newest first) with when, in a few words; and it asks about .md files from the second launch
    /// until that's answered or dismissed.
    static func checkStartWindow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let words = [30.0, 240, 7_200, 86_400 + 3_600, 3 * 86_400, 20 * 86_400].map { StartPane.when(now.addingTimeInterval(-$0), now: now, calendar: calendar) }
        expect(words[0] == "Just now" && words[1] == "4 min ago" && words[2] == "2 h ago" && words[3] == "Yesterday"
               && !words[4].contains("ago") && !words[4].isEmpty && words[5].contains(where: \.isNumber),
               "a recent file's time is a few words: just now, minutes, hours, yesterday, a weekday, a date", "\(words)")
        expect(!StartPane.asksForMarkdown(launches: 1, dismissed: false, opens: false) && StartPane.asksForMarkdown(launches: 2, dismissed: false, opens: false)
               && !StartPane.asksForMarkdown(launches: 5, dismissed: true, opens: false) && !StartPane.asksForMarkdown(launches: 5, dismissed: false, opens: true),
               "the start page asks about .md files from the second launch, until answered or dismissed")

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("hashbrown-recent-folders-\(UUID().uuidString)", isDirectory: true)
        let (older, newer, gone) = (root.appendingPathComponent("older"), root.appendingPathComponent("newer"), root.appendingPathComponent("gone"))
        for folder in [older, newer, gone] { try? fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: root) }
        let saved = UserDefaults.hashbrown.object(forKey: RecentFolders.key)
        defer { UserDefaults.hashbrown.set(saved, forKey: RecentFolders.key) }
        UserDefaults.hashbrown.removeObject(forKey: RecentFolders.key)
        var workspace = Workspace()
        workspace.add([older])
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        workspace.add([gone, newer])
        try? fm.removeItem(at: gone)
        let listed = RecentFolders.list().map(\.url.lastPathComponent)
        expect(listed == ["newer", "older"], "folders added to a window are the start page's recent folders, newest first, without the ones that have gone", "\(listed)")

        expect(AppDelegate.startPageWanted(documents: 0, windowShowing: false) && !AppDelegate.startPageWanted(documents: 1, windowShowing: false)
               && !AppDelegate.startPageWanted(documents: 0, windowShowing: true),
               "launching or reopening with nothing open shows the start page; with a document or a window open, it doesn't")
        expect(!AppDelegate.startPageWanted(documents: 0, windowShowing: false, atLaunch: true, unreadAtLaunch: true)
               && AppDelegate.startPageWanted(documents: 0, windowShowing: false, atLaunch: false, unreadAtLaunch: true),
               "files from agents opened at launch take the start page's place then, but not the Dock's start page later")
        let window = StartWindow.make()
        expect(window.tabbingMode == .disallowed && !window.isVisible, "the start page is a window of its own, not a tab among the documents")
        let file = root.appendingPathComponent("notes.md")
        try? "# Notes\n".write(to: file, atomically: true, encoding: .utf8)
        let hosting = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "# Notes\n")), fileURL: file))
        let document = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 700, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        document.contentView = hosting
        finishQueuedWork()
        expect(StartWindow.window == nil, "and a file opening closes it")
        document.contentView = nil
        document.toolbar = nil
    }

    /// The top bar is the app's own, drawn in the strip of a system toolbar that holds nothing, with the page's
    /// name on its tab. The pill of Edit, Markdown Beside the Page and Changes stays whole inside the window at
    /// every width the window can take. An unconfigured supporter has no spot and no Supporter tab.
    /// A closed tab's model, and with it the page its view holds, leaves memory: the model held the view's
    /// state, which held the model, for as long as the app ran.
    static func checkAClosedTabLetsGo() {
        weak var model: WindowTabs?
        autoreleasepool {
            let hosting = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "# A\n")), fileURL: nil))
            let window = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 820, height: 600),
                                  styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            finishQueuedWork()
            model = WindowTabs.models.object(forKey: window)
            expect(model?.sidebar != nil, "a tab's model knows its page's sidebar")
            window.close()
            window.contentView = nil
            window.toolbar = nil
        }
        let end = Date().addingTimeInterval(3)
        while model != nil && Date() < end { autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
        expect(model == nil, "a closed tab's model leaves memory, and its page with it")
    }

    /// macOS keeps a closed tab's window and its page for a while. That page took the place asked for when its file
    /// was opened again, and the new page stayed at its top (seen on the test Mac, 2026-12-29).
    static func checkAClosedTabLeavesThePlaceAskedFor() {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Closed tab", isDirectory: true)
        let file = folder.appendingPathComponent("long.md"), url = file.standardizedFileURL
        let text = "# Long\n\n" + (1...120).map { "Line \($0).\n\n" }.joined()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: file)
        func open() -> (window: NSWindow, hosting: NSView, scrolled: () -> CGFloat) {
            let hosting = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: text)), fileURL: file))
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 820, height: 500),
                                  styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            func find(_ view: NSView) -> HBTextView? { (view as? HBTextView) ?? view.subviews.lazy.compactMap(find).first }
            return (window, hosting, { find(hosting)?.enclosingScrollView?.contentView.bounds.minY ?? -1 })
        }
        func wait(until done: () -> Bool) {
            let end = Date().addingTimeInterval(3)
            repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } while !done() && Date() < end
        }
        let first = open()
        Anchors.pending[url] = .line(150)
        wait { first.scrolled() > 0 }
        expect(first.scrolled() > 0, "a file opens at the line asked for", "at \(first.scrolled())")
        first.window.close()
        Anchors.pending[url] = .line(150)
        NotificationCenter.default.post(name: Anchors.arrived, object: nil)
        let second = open()
        wait { second.scrolled() > 0 }
        expect(second.scrolled() > 0, "and again once its tab was closed", "at \(second.scrolled())")
        let secondModel = WindowTabs.models.object(forKey: second.window)
        second.window.close()
        second.window.contentView = nil
        Anchors.pending[url] = .line(150)
        NotificationCenter.default.post(name: Anchors.arrived, object: nil)
        let third = open()
        wait { third.scrolled() > 0 }
        expect(secondModel?.closed == true && third.scrolled() > 0,
               "and again once a closed tab’s view has left its window",
               "closed \(String(describing: secondModel?.closed)), at \(third.scrolled())")
        _ = (first.hosting, second.hosting, third.hosting)
        Anchors.pending[url] = nil
        for window in [first.window, second.window, third.window] { window.contentView = nil; window.toolbar = nil }
        third.window.close()
    }

    static func checkTopBar() {
        let prior = AppState.supporterReady
        AppState.supporterReady = false
        defer { AppState.supporterReady = prior }
        expect(!AppState.shared.showsSupporter, "the unconfigured supporter switch hides the spot")
        expect(SettingsTab.shown == [.general, .appearance, .typography, .quickLook, .commandLine], "and Settings has no Supporter tab", "\(SettingsTab.shown)")
        AppState.supporterReady = true
        expect(AppState.shared.showsSupporter, "one readiness switch restores the real supporter path")
        expect(SettingsTab.shown.last == .supporter, "and Settings shows the Supporter tab", "\(SettingsTab.shown)")
        AppState.supporterReady = false

        // With the chat's button, on a Mac without Rex too: the bar at its fullest.
        let rex = Rex.path
        Rex.path = "/stand-in/rex"
        defer { Rex.path = rex }
        let hosting = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "# A page\n\nWords.\n")), fileURL: nil))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 820, height: 600),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.contentView = hosting
        finishQueuedWork()
        defer { window.contentView = nil; window.toolbar = nil }
        expect(window.toolbar?.items.isEmpty == true && window.titleVisibility == .hidden,
               "the document window's own toolbar holds nothing, and its title is out of the top strip",
               "\(window.toolbar?.items.count ?? -1) items, title \(window.titleVisibility == .hidden ? "hidden" : "showing")")
        func find(_ view: NSView) -> ViewPill? { (view as? ViewPill) ?? view.subviews.lazy.compactMap(find).first }
        guard let pill = find(hosting) else { return expect(false, "the top bar has the pill of Edit, Beside the Page and Changes") }
        // The page's pane starts where the bar's strip ends.
        func pageScroll(_ view: NSView) -> NSScrollView? { (view as? HBTextView)?.enclosingScrollView ?? view.subviews.lazy.compactMap(pageScroll).first }
        let strip = window.frame.height - window.contentLayoutRect.maxY
        let pageTop = pageScroll(hosting).map { window.frame.height - $0.convert($0.bounds, to: nil).maxY } ?? -1
        expect(strip == TopBar.height && pageTop == TopBar.height, "the window's top strip is as tall as the bar, and the page starts right under it",
               "strip \(strip), page from \(pageTop), bar \(TopBar.height)")
        // A split view of the system's around the page reached up over the bar and took the pointer from the tabs.
        func splits(_ view: NSView) -> [NSSplitView] { ((view as? NSSplitView).map { [$0] } ?? []) + view.subviews.flatMap(splits) }
        let over = splits(hosting).filter { window.frame.height - $0.convert($0.bounds, to: nil).maxY < TopBar.height }
        expect(over.isEmpty && window.titlebarAppearsTransparent, "no split view of the system's lies over the top bar, and the strip is clear, so a tab gets its hover and its drag", "\(over)")
        let least = Int(hosting.fittingSize.width.rounded(.up))
        expect(least <= 480, "a window with its top bar can be as narrow as 480 points", "\(least)")
        var cut: [Int] = []
        for width in stride(from: least, through: 1400, by: 20) {
            var frame = window.frame
            frame.size.width = CGFloat(width)
            window.setFrame(frame, display: false)
            window.layoutIfNeeded()
            RunLoop.main.run(mode: .default, before: Date())
            let at = pill.convert(pill.bounds, to: nil)
            if at.minX < TopBar.lead || at.maxX > CGFloat(width) || at.width < 100 || abs(at.midY - (frame.height - TopBar.height / 2)) > 3 { cut.append(width) }
        }
        expect(cut.isEmpty, "the pill is whole, in the top strip and inside the window at every width from the narrowest to 1,400 points", "\(cut)")
        // The page is a pane with the window's ground all round it, and the bar a pane of its own above it.
        let room = pageScroll(hosting).map { $0.convert($0.bounds, to: nil) } ?? .zero
        expect(room.minX == DocumentView.edge && room.maxX == window.frame.width - DocumentView.edge,
               "the page's pane stops an edge short of the window at both sides, with no sidebar showing too", "\(room.minX) to \(room.maxX) of \(window.frame.width)")
        let paned = pill.convert(pill.bounds, to: nil).maxX
        UserDefaults.hashbrown.set(false, forKey: TopBar.wash)
        defer { UserDefaults.hashbrown.removeObject(forKey: TopBar.wash) }
        finishQueuedWork()
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        window.layoutIfNeeded()
        let plain = pill.convert(pill.bounds, to: nil).maxX
        expect(plain == paned + DocumentView.edge, "with the gradient off (Settings → Appearance) the bar has no pane of its own: its icons go on to the window's edge",
               "pill ends at \(paned) with the pane, \(plain) without")
    }

    /// The version history beside the page has a divider of the app's own (the system's split view lay over the
    /// top bar): the panel opens 300 points wide at the page's right, and the divider takes it from 260 to 380.
    static func checkHistoryBeside() {
        let repo = briefFixture()
        defer { try? FileManager.default.removeItem(at: repo) }
        let file = repo.appendingPathComponent("history.md")
        try? briefWorking.write(to: file, atomically: true, encoding: .utf8)
        let hosting = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: briefWorking)), fileURL: file))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 1000, height: 640),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.contentView = hosting
        finishQueuedWork()
        defer { window.contentView = nil; window.toolbar = nil }
        func pageText(_ view: NSView) -> HBTextView? { (view as? HBTextView) ?? view.subviews.lazy.compactMap(pageText).first }
        guard let text = pageText(hosting), let page = (text.delegate as? PageRepresentable.Coordinator)?.page,
              let scroll = text.enclosingScrollView else { return expect(false, "the document window has its page") }
        let end = Date().addingTimeInterval(5)
        while !page.tracked, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        page.toggleHistory()
        func dividers(_ view: NSView) -> [PaneDividerView] { ((view as? PaneDividerView).map { [$0] } ?? []) + view.subviews.flatMap(dividers) }
        func settle() { finishQueuedWork(); hosting.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)); hosting.layoutSubtreeIfNeeded() }
        // The one at the page's right; the sidebar's, if it shows, is at its left.
        func divider() -> PaneDividerView? { dividers(hosting).max { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX } }
        // The page's pane ends an edge before the window does.
        let paneEnd = 1000 - DocumentView.edge
        func panel() -> CGFloat { divider().map { paneEnd - $0.convert($0.bounds, to: nil).maxX } ?? -1 }
        settle()
        let pageEnd = scroll.convert(scroll.bounds, to: nil).maxX
        expect(page.showHistory && panel() == 300 && pageEnd == paneEnd - 300 - PaneDivider.thickness,
               "the version history opens 300 points wide at the page's right, after a divider", "panel \(panel()), page ends at \(pageEnd)")
        _ = divider()?.accessibilityPerformDecrement()
        settle()
        let wider = panel()
        for _ in 0..<8 { _ = divider()?.accessibilityPerformDecrement(); settle() }
        let widest = panel()
        for _ in 0..<12 { _ = divider()?.accessibilityPerformIncrement(); settle() }
        expect(wider == 320 && widest == 380 && panel() == 260, "the divider moved left widens the panel, to 380 points at most, and moved right narrows it to 260",
               "\(wider), \(widest), \(panel())")
    }

    /// View → Tabs in Sidebar: while the sidebar is open the tabs are a list at its top and the top bar has no row
    /// of them; with the sidebar gone they're back in the bar; and a new tab takes the window's folders.
    /// When a link or Folder Review navigates in place, the window's document is pointed at the other file
    /// (`SidebarOpen.show`, seen with a real document on macOS 27), and the page follows its document. This
    /// holds the page's half: another file and other contents in the same window show that file, scrolled to
    /// the line the pick asked for, with the first file's history gone.
    static func checkPageFollowsItsDocument() {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("hashbrown-follow-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let (first, second) = (folder.appendingPathComponent("first.md"), folder.appendingPathComponent("second.md"))
        let one = "# First\n\nWords.\n"
        let two = "# Second\n\n" + (1...120).map { "Paragraph \($0).\n\n" }.joined() + "## Far down\n\nThe end.\n"
        try? Data(one.utf8).write(to: first)
        try? Data(two.utf8).write(to: second)
        let hosting = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: one)), fileURL: first))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 820, height: 500),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.contentView = nil; window.toolbar = nil; window.close() }
        func texts(in view: NSView?) -> [HBTextView] {
            guard let view else { return [] }
            return ((view as? HBTextView).map { [$0] } ?? []) + view.subviews.flatMap { texts(in: $0) }
        }
        func settle(until done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.05)); window.layoutIfNeeded() } while !done() && Date() < end
            finishQueuedWork()
        }
        settle { texts(in: hosting).first?.page?.fileURL == first }
        guard let text = texts(in: hosting).first, let page = text.page else { return expect(false, "a document window opens with its page") }
        page.showHistory = true
        // Picked into a page that was being written on, as a blank new tab is.
        page.setEditing(true)
        SidebarOpen.picked.insert(second)
        Anchors.pending[second.standardizedFileURL] = .heading("far-down")
        hosting.rootView = DocumentView(document: .constant(HashbrownDocument(text: two)), fileURL: second)
        settle { page.fileURL == second && Anchors.pending[second.standardizedFileURL] == nil && (text.enclosingScrollView?.contentView.bounds.minY ?? 0) > 0 }
        expect(page.fileURL == second && page.rawText == two && window.title == "second.md", "another file picked for a tab is the tab's page, under its name",
               "\(page.fileURL?.lastPathComponent ?? "none"), title \(window.title)")
        expect(!page.showHistory, "without the history of the file before")
        expect(!page.editing, "and for reading, as a file opens, though the page before was being written on")
        expect(Anchors.pending[second.standardizedFileURL] == nil && (text.enclosingScrollView?.contentView.bounds.minY ?? 0) > 0,
               "and scrolled to the heading the pick asked for", "at \(text.enclosingScrollView?.contentView.bounds.minY ?? -1)")
        // A file picked with no place asked for opens at its top, not where the file before was scrolled to
        // (seen on the test Mac, 2026-12-09: a file picked under a page scrolled to its end opened part-way down).
        let third = folder.appendingPathComponent("third.md")
        let three = "# Third\n\n" + (1...120).map { "Line \($0).\n\n" }.joined()
        try? Data(three.utf8).write(to: third)
        SidebarOpen.picked.insert(third)
        hosting.rootView = DocumentView(document: .constant(HashbrownDocument(text: three)), fileURL: third)
        settle { page.fileURL == third && (text.enclosingScrollView?.contentView.bounds.minY ?? 1) == 0 }
        expect(page.fileURL == third && (text.enclosingScrollView?.contentView.bounds.minY ?? 1) == 0, "a file picked with no place asked for opens at its top",
               "at \(text.enclosingScrollView?.contentView.bounds.minY ?? -1)")
        // A file with nothing in it yet, as the sidebar's New File… makes one, is for writing.
        let fourth = folder.appendingPathComponent("fourth.md")
        try? Data().write(to: fourth)
        SidebarOpen.picked.insert(fourth)
        // An empty document made here is the welcome page until that's been shown once.
        UserDefaults.hashbrown.set(true, forKey: "HBWelcomed")
        hosting.rootView = DocumentView(document: .constant(HashbrownDocument(text: "")), fileURL: fourth)
        settle { page.fileURL == fourth && page.editing }
        expect(page.fileURL == fourth && page.editing, "a picked file with nothing in it opens for writing")
    }

    /// The sidebar's New File…: the file is made where its name says, `.md` unless the name has an ending, with
    /// the folders in its name; never over a file that's there, and never outside the folder.
    static func checkNewFile() {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("hashbrown-new-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        let inside = folder.appendingPathComponent("inside", isDirectory: true)
        try? fm.createDirectory(at: inside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let idea = inside.appendingPathComponent("idea.md")
        expect((try? Workspace.create(" idea ", in: inside))?.path == idea.path && (try? Data(contentsOf: idea))?.isEmpty == true,
               "New File… makes an empty file, .md when its name has no ending")
        let plan = inside.appendingPathComponent("drafts/plan.txt")
        expect((try? Workspace.create("drafts/plan.txt", in: inside))?.path == plan.path && fm.fileExists(atPath: plan.path),
               "a name with a folder in it makes the folder too, and an ending of its own is kept")
        // Add Folder…: a folder inside a listed one is shown there; another folder of the same name is added.
        let elsewhere = folder.appendingPathComponent("elsewhere/drafts", isDirectory: true)
        try? fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        var listing = Workspace()
        listing.add([inside])
        let drafts = inside.appendingPathComponent("drafts", isDirectory: true)
        let shown = listing.add([drafts])
        expect(listing.folders == [inside] && shown?.resolvingSymlinksInPath().path == drafts.path && listing.expanded.contains(drafts),
               "a folder added that's already inside a listed one isn't listed twice: it's unfolded and shown", "\(listing.folders.map(\.lastPathComponent)) \(String(describing: shown))")
        expect(listing.add([elsewhere]) == nil && listing.folders == [inside, elsewhere], "a folder of the same name somewhere else is added as ever")
        listing.hidden = [drafts]
        listing.folders = [inside]
        expect(listing.add([drafts]) == nil && listing.folders == [inside, drafts], "and so is one that's hidden where it is")
        // The other way round: the folder that holds a listed one is added (the review, 2026-12-09).
        var upward = Workspace()
        upward.add([elsewhere, drafts])
        upward.add([inside])
        expect(upward.folders == [elsewhere, inside] && upward.expanded.contains(drafts) && upward.expanded.contains(inside),
               "a folder added that holds a listed one takes its place, with that one unfolded inside it", "\(upward.folders.map(\.path))")
        // Unless the sidebar wouldn't list it from there: under a folder the walk never enters, a folder added on
        // purpose went from the sidebar and from search once its parent was added (the second review, 2026-12-09).
        let tucked = inside.appendingPathComponent(".notes/review", isDirectory: true)
        let vendored = inside.appendingPathComponent("node_modules/pkg/docs", isDirectory: true)
        for folder in [tucked, vendored] {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try? "# Kept\n".write(to: folder.appendingPathComponent("kept.md"), atomically: true, encoding: .utf8)
        }
        var reached = Workspace()
        reached.add([tucked, vendored, drafts])
        reached.add([inside])
        expect(reached.folders == [tucked, vendored, inside],
               "a listed folder its parent's list wouldn't reach stays listed when the parent is added", "\(reached.folders.map(\.lastPathComponent))")
        // Nor one with no listed file in it: it was a row of its own, and the parent's list left it out (the third
        // review, 2026-12-13). And a parent that's hidden in the workspace lists nothing at all.
        let blank = inside.appendingPathComponent("blank", isDirectory: true)
        try? fm.createDirectory(at: blank, withIntermediateDirectories: true)
        var empty = Workspace()
        empty.add([blank])
        empty.add([inside])
        let rows = FolderScan.scan(inside, keep: MadeFolders.all).children?.map(\.name) ?? []
        expect(empty.folders == [inside] && rows.contains("blank"), "an empty folder keeps its row when the folder that holds it is added", "\(rows)")
        var veiled = Workspace()
        veiled.add([drafts])
        veiled.hidden = [inside]
        veiled.add([inside])
        expect(veiled.folders.contains(drafts), "a listed folder stays when the one added over it is hidden", "\(veiled.folders.map(\.lastPathComponent))")
        expect((try? Workspace.create("settings.json", in: inside)) == nil && !fm.fileExists(atPath: inside.appendingPathComponent("settings.json").path)
               && (try? Workspace.create("page.html", in: inside)) == nil,
               "New File… makes no JSON or HTML file: the page couldn't write in it")
        let watched = open(idea.path, O_EVTONLY)
        defer { close(watched) }
        expect(FileWatch.moved(idea, fd: watched) == nil, "an open file that's where it was hasn't moved")
        let renamed = inside.appendingPathComponent("renamed.md")
        try? fm.moveItem(at: idea, to: renamed)
        // The system's own answer: under /private, where the temporary folder really is.
        expect(FileWatch.moved(idea, fd: watched)?.resolvingSymlinksInPath().path == renamed.path, "one renamed by another program is found under its new name",
               "\(String(describing: FileWatch.moved(idea, fd: watched)))")
        try? Data("swapped in".utf8).write(to: idea)
        expect(FileWatch.moved(idea, fd: watched) == nil, "unless a file took its place, as a save does")
        try? fm.removeItem(at: renamed)
        try? fm.removeItem(at: idea)
        expect(FileWatch.moved(idea, fd: watched) == nil, "and a file that was deleted went nowhere")
        try? Data("kept".utf8).write(to: idea)
        expect((try? Workspace.create("idea", in: inside)) == nil && (try? Data(contentsOf: idea)) == Data("kept".utf8),
               "a name that's taken makes nothing, and the file there keeps its words")
        expect((try? Workspace.create("../out", in: inside)) == nil && !fm.fileExists(atPath: folder.appendingPathComponent("out.md").path),
               "a name that leads out of the folder makes nothing")
        expect((try? Workspace.create("", in: inside))?.lastPathComponent == "Untitled.md", "with no name it's Untitled.md")

        // New Folder…: the folder, and the sidebar's list with it in while it's empty.
        func names(_ node: FolderNode) -> [String] {
            (node.children ?? []).flatMap { child in child.children == nil ? [child.name] : ["\(child.name)/"] + names(child).map { "\(child.name)/\($0)" } }
        }
        let spring = inside.appendingPathComponent("plans/spring", isDirectory: true)
        var isFolder: ObjCBool = false
        let made = try? Workspace.createFolder(" plans/spring ", in: inside)
        expect(made?.path == spring.path && fm.fileExists(atPath: spring.path, isDirectory: &isFolder) && isFolder.boolValue,
               "New Folder… makes the folder, and the folders its name goes through")
        expect((try? Workspace.createFolder("plans/spring", in: inside)) == nil, "a folder that's there isn't made again")
        expect((try? Workspace.createFolder("../out", in: inside)) == nil && !fm.fileExists(atPath: folder.appendingPathComponent("out").path),
               "nor one outside the folder")
        expect(!names(FolderScan.scan(inside, keep: MadeFolders.all)).contains("plans/spring/"), "an empty folder isn't listed by itself")
        made.map(MadeFolders.add)
        expect(names(FolderScan.scan(inside, keep: MadeFolders.all)).contains("plans/spring/"), "one made with New Folder… is, while it's empty",
               "\(names(FolderScan.scan(inside, keep: MadeFolders.all)))")
        try? fm.removeItem(at: spring)
        MadeFolders.add(inside)
        expect(!MadeFolders.all.contains { $0.lastPathComponent == "spring" }, "and one that has gone is forgotten")
    }

    /// A file made in the sidebar opens in a tab after the open one when that tab holds a file or has anything
    /// typed in it, and takes a blank Untitled tab in place; the window's sidebar stays as it was.
    static func checkNewFileOpensInOwnTab() {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("hashbrown-new-tab-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let existing = folder.appendingPathComponent("existing.md")
        let first = folder.appendingPathComponent("first.md")
        let second = folder.appendingPathComponent("second.md")
        let third = folder.appendingPathComponent("third.md")
        try? Data("# Existing\n".utf8).write(to: existing)
        for file in [first, second, third] { try? Data().write(to: file) }

        var space = Workspace()
        space.folders = [folder]
        let expectedSidebar = WindowTabs.Sidebar(shown: true, workspace: space, query: "notes", width: 260)

        var createdWindows: [NSWindow] = []
        var createdDocs: [NSDocument] = []
        var handedSidebars: [URL: WindowTabs.Sidebar] = [:]
        let oldOpen = SidebarOpen.openDocument
        defer {
            SidebarOpen.openDocument = oldOpen
            for doc in createdDocs { NSDocumentController.shared.removeDocument(doc) }
            for win in createdWindows { win.close() }
        }
        SidebarOpen.openDocument = { url, done in
            let doc = ReadingDocument()
            doc.fileURL = url
            let win = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            doc.addWindowController(NSWindowController(window: win))
            NSDocumentController.shared.addDocument(doc)
            createdDocs.append(doc)
            createdWindows.append(win)
            if let handed = SidebarOpen.take(url) { handedSidebars[url] = handed }
            done(doc, nil)
        }

        func makeWindow(file: URL?) -> (NSWindow, ReadingDocument, WindowTabs) {
            let win = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            let doc = ReadingDocument()
            doc.fileURL = file
            doc.addWindowController(NSWindowController(window: win))
            NSDocumentController.shared.addDocument(doc)
            let tabs = WindowTabs()
            tabs.attach(win)
            var kept = expectedSidebar
            tabs.sidebar = (get: { kept }, set: { kept = $0 })
            createdDocs.append(doc)
            createdWindows.append(win)
            return (win, doc, tabs)
        }

        let guide = folder.appendingPathComponent("Field guide.md")
        let readme = folder.appendingPathComponent("README.md")
        let map = folder.appendingPathComponent("Map.md")
        for file in [guide, readme, map] { try? Data("# Notes\n".utf8).write(to: file) }
        let (guideWindow, guideDoc, guideTabs) = makeWindow(file: guide)
        let (readmeWindow, readmeDoc, readmeTabs) = makeWindow(file: readme)
        readmeWindow.addTabbedWindow(guideWindow, ordered: .above)
        readmeWindow.tabGroup?.selectedWindow = guideWindow
        let reused = SidebarOpen.open(map, from: guideWindow, newTab: false)
        let group = guideWindow.tabGroup
        expect(!reused && guideDoc.fileURL == guide && group?.windows.count == 3 &&
               group?.selectedWindow === createdWindows.last && handedSidebars[map] == expectedSidebar,
               "a sidebar click opens a separate tab and preserves the named Field guide tab")
        let tabCount = group?.windows.count
        SidebarOpen.open(readme, from: guideWindow, newTab: false)
        expect(readmeDoc.shown && group?.windows.count == tabCount,
               "an open README receives focus without adding or replacing a tab")
        let next = folder.appendingPathComponent("Next.md")
        try? Data("# Next\n".utf8).write(to: next)
        let navigated = SidebarOpen.open(next, from: guideWindow, newTab: false, replaceNamed: true)
        expect(navigated && guideDoc.fileURL == next && group?.windows.count == tabCount,
               "links and Folder Review can still navigate in place")
        let (draft, draftDoc, draftTabs) = makeWindow(file: nil)
        draftDoc.updateChangeCount(.changeDone)
        let edited = folder.appendingPathComponent("edited.md")
        try? Data("Text\n".utf8).write(to: edited)
        SidebarOpen.open(edited, from: draft, newTab: false)
        expect(draftDoc.isDocumentEdited && draftDoc.fileURL == nil && draft.tabGroup?.windows.count == 2,
               "a sidebar click leaves an edited Untitled document in its own tab")
        draftDoc.updateChangeCount(.changeCleared)
        _ = (guideTabs, readmeTabs, draftTabs)

        // Case 1: current tab holds a file -> opens in a tab right after it, keeping the sidebar.
        let (win1, doc1, tabs1) = makeWindow(file: existing)
        let (tail, _, tabsTail) = makeWindow(file: nil)
        win1.addTabbedWindow(tail, ordered: .above)
        win1.tabGroup?.selectedWindow = win1
        _ = (tabs1, tabsTail)
        let reusedForFile = SidebarOpen.openNewFile(first, from: win1, current: existing, hasText: false)
        let group1 = win1.tabGroup?.windows ?? []
        expect(!reusedForFile && doc1.fileURL == existing && group1.count == 3 && group1[0] === win1 && group1[2] === tail
               && win1.tabGroup?.selectedWindow === group1[1] && handedSidebars[first] == expectedSidebar && WindowTabs.sidebar(of: win1) == expectedSidebar,
               "New File… from a tab holding a file opens in a tab after it and keeps the sidebar",
               "reused \(reusedForFile), doc1 \(doc1.fileURL?.lastPathComponent ?? "nil"), tabs \(group1.count), handed \(handedSidebars[first] == expectedSidebar)")

        // Case 2: current tab is Untitled with text typed in it -> opens in a tab after it, keeping the sidebar.
        let (win2, doc2, tabs2) = makeWindow(file: nil)
        let (tail2, _, tabsTail2) = makeWindow(file: nil)
        win2.addTabbedWindow(tail2, ordered: .above)
        win2.tabGroup?.selectedWindow = win2
        _ = (tabs2, tabsTail2)
        let reusedForDraft = SidebarOpen.openNewFile(second, from: win2, current: nil, hasText: true)
        let group2 = win2.tabGroup?.windows ?? []
        expect(!reusedForDraft && doc2.fileURL == nil && group2.count == 3 && group2[0] === win2 && group2[2] === tail2
               && win2.tabGroup?.selectedWindow === group2[1] && handedSidebars[second] == expectedSidebar && WindowTabs.sidebar(of: win2) == expectedSidebar,
               "New File… from an Untitled tab with text opens in a tab after it and keeps the sidebar",
               "reused \(reusedForDraft), doc2 \(doc2.fileURL?.lastPathComponent ?? "nil"), tabs \(group2.count)")

        // Case 3: blank Untitled tab -> takes this tab in place, keeping the sidebar.
        let (win3, doc3, tabs3) = makeWindow(file: nil)
        _ = tabs3
        let reusedForBlank = SidebarOpen.openNewFile(third, from: win3, current: nil, hasText: false)
        expect(reusedForBlank && doc3.fileURL == third && handedSidebars[third] == nil && WindowTabs.sidebar(of: win3) == expectedSidebar,
               "New File… from a blank Untitled tab takes that tab in place and keeps the sidebar",
               "reused \(reusedForBlank), doc3 \(doc3.fileURL?.lastPathComponent ?? "nil")")

        // Case 4: live blank Untitled DocumentView (in Edit, nothing typed, as the tab row's + creates it):
        // an empty Markdown page carries one synthetic block separator ("\n", HBKey.sep) in its text view,
        // so page.hasText must be false and New File… must take that tab in place instead of opening another.
        let liveBlank = folder.appendingPathComponent("live-blank.md")
        let liveTyped = folder.appendingPathComponent("live-typed.md")
        let liveSpace = folder.appendingPathComponent("live-space.md")
        for file in [liveBlank, liveTyped, liveSpace] { try? Data().write(to: file) }
        let welcomedBefore = UserDefaults.hashbrown.object(forKey: "HBWelcomed")
        UserDefaults.hashbrown.set(true, forKey: "HBWelcomed")
        defer {
            if let welcomedBefore { UserDefaults.hashbrown.set(welcomedBefore, forKey: "HBWelcomed") }
            else { UserDefaults.hashbrown.removeObject(forKey: "HBWelcomed") }
            FolderTrees.shared.forget(folder)
            try? fm.removeItem(at: SidebarRecord.file(for: folder))
        }
        func findViews<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
            guard let view else { return [] }
            return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { findViews(type, in: $0) }
        }
        func settleWindows(_ windows: [NSWindow], until done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.05)); windows.forEach { $0.layoutIfNeeded() } } while !done() && Date() < end
            finishQueuedWork()
        }
        autoreleasepool {
            let (baseWin, _, baseTabs) = makeWindow(file: existing)
            baseWin.setContentSize(NSSize(width: 820, height: 640))
            _ = baseTabs
            SidebarOpen.handoff[nil] = expectedSidebar
            let blankHost = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "")), fileURL: nil))
            let blankWin = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 820, height: 640),
                                    styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            blankWin.isReleasedWhenClosed = false
            blankWin.contentView = blankHost
            let blankDoc = ReadingDocument()
            blankDoc.fileURL = nil
            blankDoc.addWindowController(NSWindowController(window: blankWin))
            NSDocumentController.shared.addDocument(blankDoc)
            defer {
                blankWin.tabGroup?.removeWindow(blankWin)
                NSDocumentController.shared.removeDocument(blankDoc)
                blankWin.close(); blankWin.contentView = nil; blankWin.toolbar = nil
            }
            baseWin.addTabbedWindow(blankWin, ordered: .above)
            baseWin.tabGroup?.selectedWindow = blankWin
            settleWindows([baseWin, blankWin]) {
                findViews(HBTextView.self, in: blankHost).first?.page?.editing == true
                    && findViews(TabsHook.self, in: blankHost).first?.tabs.sidebar != nil
            }
            guard let textView = findViews(HBTextView.self, in: blankHost).first, let page = textView.page else {
                return expect(false, "live blank Untitled tab initialized in Edit")
            }
            let hasTextOnBlank = page.hasText
            let reusedLiveBlank = SidebarOpen.openNewFile(liveBlank, from: blankWin, current: page.fileURL, hasText: hasTextOnBlank)
            let tabsAfterBlank = baseWin.tabGroup?.windows.count ?? 0
            expect(!hasTextOnBlank && reusedLiveBlank && blankDoc.fileURL == liveBlank && tabsAfterBlank == 2 && handedSidebars[liveBlank] == nil,
                   "New File… from a live blank Untitled tab in Edit takes that tab instead of leaving it behind",
                   "hasText=\(hasTextOnBlank), textLen=\(textView.string.count), reused=\(reusedLiveBlank), tabs=\(tabsAfterBlank), doc=\(blankDoc.fileURL?.lastPathComponent ?? "nil")")

            // Typing a space or text into a live Untitled tab makes hasText true and opens New File… in a new tab.
            let (baseWin2, _, baseTabs2) = makeWindow(file: existing)
            baseWin2.setContentSize(NSSize(width: 820, height: 640))
            _ = baseTabs2
            SidebarOpen.handoff[nil] = expectedSidebar
            let typedHost = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "")), fileURL: nil))
            let typedWin = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 820, height: 640),
                                    styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            typedWin.isReleasedWhenClosed = false
            typedWin.contentView = typedHost
            let typedDoc = ReadingDocument()
            typedDoc.fileURL = nil
            typedDoc.addWindowController(NSWindowController(window: typedWin))
            NSDocumentController.shared.addDocument(typedDoc)
            defer {
                typedWin.tabGroup?.removeWindow(typedWin)
                NSDocumentController.shared.removeDocument(typedDoc)
                typedWin.close(); typedWin.contentView = nil; typedWin.toolbar = nil
            }
            baseWin2.addTabbedWindow(typedWin, ordered: .above)
            baseWin2.tabGroup?.selectedWindow = typedWin
            settleWindows([baseWin2, typedWin]) {
                findViews(HBTextView.self, in: typedHost).first?.page?.editing == true
                    && findViews(TabsHook.self, in: typedHost).first?.tabs.sidebar != nil
            }
            guard let tv2 = findViews(HBTextView.self, in: typedHost).first, let page2 = tv2.page else {
                return expect(false, "live typed Untitled tab initialized in Edit")
            }
            // Insert a single space through real keyboard input (unserialized whitespace in text storage;
            // doc kept unedited to isolate page.hasText).
            tv2.setSelectedRange(NSRange(location: 0, length: 0))
            tv2.insertText(" ", replacementRange: tv2.selectedRange())
            typedDoc.updateChangeCount(.changeCleared)
            let hasSpace = page2.hasText
            let reusedAfterSpace = SidebarOpen.openNewFile(liveSpace, from: typedWin, current: page2.fileURL, hasText: hasSpace)
            expect(hasSpace && !reusedAfterSpace && typedDoc.fileURL == nil && (baseWin2.tabGroup?.windows.count ?? 0) == 3,
                   "New File… from a live Untitled tab with whitespace typed opens in a new tab",
                   "hasSpace=\(hasSpace), reused=\(reusedAfterSpace), tabs=\(baseWin2.tabGroup?.windows.count ?? 0)")

            // Now type real text through real keyboard input: opens in a new tab (keeping the draft).
            tv2.insertText("Draft", replacementRange: NSRange(location: 0, length: 1))
            typedDoc.updateChangeCount(.changeCleared)
            let hasTyped = page2.hasText
            let reusedAfterTyped = SidebarOpen.openNewFile(liveTyped, from: typedWin, current: page2.fileURL, hasText: hasTyped)
            expect(hasTyped && !reusedAfterTyped && typedDoc.fileURL == nil && (baseWin2.tabGroup?.windows.count ?? 0) == 4,
                   "New File… from a live Untitled tab with text typed opens in a new tab",
                   "hasTyped=\(hasTyped), reused=\(reusedAfterTyped), tabs=\(baseWin2.tabGroup?.windows.count ?? 0)")
        }
        autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    /// Reopen Closed Tab (⇧⌘T): LIFO order, 20-tab limit, only tabs holding a file, never a close cancelled
    /// at the save prompt, missing files passed over, reopens in the window it was closed in (else the front one),
    /// menu item disabled when none, and command palette row present when available.
    static func checkReopenClosedTab() {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("hashbrown-reopen-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            ClosedTabs.shared.clear()
            try? fm.removeItem(at: folder)
        }
        ClosedTabs.shared.clear()

        expect(!HashbrownCommands.canReopenClosedTab(), "File › Reopen Closed Tab starts disabled when no tab has closed")

        let page = Page("# Test\n")
        let paletteEmpty = Palette(page: page.controller, workspace: .constant(Workspace()), start: .commands)
        expect(!paletteEmpty.rows.contains { $0.id == "reopenTab" }, "the command palette hides Reopen Closed Tab when there is none")

        // A delegate that cancels close until allowed (as the save prompt's Cancel does).
        final class CloseGate: NSObject, NSWindowDelegate {
            var allow = false
            func windowShouldClose(_ sender: NSWindow) -> Bool { allow }
        }

        let files = (1...23).map { folder.appendingPathComponent("note-\($0).md") }
        for file in files { try? Data("# \(file.lastPathComponent)\n".utf8).write(to: file) }

        var docs: [NSDocument] = []
        var wins: [NSWindow] = []
        var tabModels: [WindowTabs] = []
        let oldOpen = SidebarOpen.openDocument
        defer {
            SidebarOpen.openDocument = oldOpen
            for doc in docs { NSDocumentController.shared.removeDocument(doc) }
            for win in wins { win.close() }
            tabModels.removeAll()
        }
        SidebarOpen.openDocument = { url, done in
            let doc = ReadingDocument()
            doc.fileURL = url
            let win = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            doc.addWindowController(NSWindowController(window: win))
            NSDocumentController.shared.addDocument(doc)
            docs.append(doc)
            wins.append(win)
            done(doc, nil)
        }

        func makeTab(file: URL?) -> (NSWindow, ReadingDocument, WindowTabs) {
            let win = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            let doc = ReadingDocument()
            doc.fileURL = file
            doc.addWindowController(NSWindowController(window: win))
            NSDocumentController.shared.addDocument(doc)
            let tabs = WindowTabs()
            tabs.attach(win)
            tabs.fileURL = { file }
            docs.append(doc)
            wins.append(win)
            tabModels.append(tabs)
            return (win, doc, tabs)
        }

        // Cancelled close is not recorded; closing an Untitled tab is not recorded; real close IS recorded.
        let gate = CloseGate()
        let (winA, _, tabsA) = makeTab(file: files[0])
        let (winKeep, _, tabsKeep) = makeTab(file: files[1])
        winKeep.addTabbedWindow(winA, ordered: .above)
        winA.delegate = gate
        winA.performClose(nil)
        expect(!ClosedTabs.shared.canReopen && ClosedTabs.shared.urls.isEmpty,
               "a close cancelled at the save prompt is not recorded", "\(ClosedTabs.shared.urls)")

        let (winUntitled, _, tabsUntitled) = makeTab(file: nil)
        winUntitled.performClose(nil)
        expect(!ClosedTabs.shared.canReopen && ClosedTabs.shared.urls.isEmpty,
               "closing an Untitled tab with no file is not recorded", "\(ClosedTabs.shared.urls)")

        gate.allow = true
        winA.performClose(nil)
        _ = (tabsA, tabsKeep, tabsUntitled)
        expect(ClosedTabs.shared.canReopen && HashbrownCommands.canReopenClosedTab() && ClosedTabs.shared.urls == [files[0]],
               "once a file tab actually closes, it is recorded and Reopen Closed Tab enables", "\(ClosedTabs.shared.urls.map(\.lastPathComponent))")

        let paletteWithClosed = Palette(page: page.controller, workspace: .constant(Workspace()), start: .commands)
        let row = paletteWithClosed.rows.first { $0.id == "reopenTab" }
        expect(row?.title == "Reopen Closed Tab" && row?.key == "⇧⌘T",
               "the command palette offers Reopen Closed Tab (⇧⌘T) once a tab has closed", "\(String(describing: row?.title))")

        // Reopens in the window it was closed in (winKeep's tab group), even when another window is in front.
        let (winOther, _, tabsOther) = makeTab(file: files[2])
        _ = tabsOther
        let reopened = ClosedTabs.shared.reopen(front: winOther)
        let keepGroup = winKeep.tabGroup?.windows ?? []
        expect(reopened == files[0] && keepGroup.count == 2 && keepGroup[0] === winKeep && winKeep.tabGroup?.selectedWindow === keepGroup[1]
               && !HashbrownCommands.canReopenClosedTab(),
               "reopening puts the file back as a tab after the open one in the window it was closed in, and disables when the list empties",
               "reopened \(reopened?.lastPathComponent ?? "nil"), group \(keepGroup.count)")

        // Window it was closed in is gone -> falls back to the front window.
        let (winSolo, _, tabsSolo) = makeTab(file: files[3])
        _ = tabsSolo
        winSolo.performClose(nil)
        let reopenedFallback = ClosedTabs.shared.reopen(front: winOther)
        let otherGroup = winOther.tabGroup?.windows ?? []
        expect(reopenedFallback == files[3] && otherGroup.count == 2 && otherGroup[0] === winOther && winOther.tabGroup?.selectedWindow === otherGroup[1],
               "when the original window is gone, reopening puts the tab after the open one in the front window",
               "reopened \(reopenedFallback?.lastPathComponent ?? "nil"), otherGroup \(otherGroup.count)")

        // Order (LIFO), 20-tab limit, and passing over a deleted file.
        ClosedTabs.shared.clear()
        for file in files { ClosedTabs.shared.record(file, closedIn: nil) }
        expect(ClosedTabs.shared.urls.count == 20 && ClosedTabs.shared.urls.first == files[3] && ClosedTabs.shared.urls.last == files[22],
               "closed tabs are capped at 20, keeping the newest in order",
               "count \(ClosedTabs.shared.urls.count), first \(ClosedTabs.shared.urls.first?.lastPathComponent ?? "nil"), last \(ClosedTabs.shared.urls.last?.lastPathComponent ?? "nil")")

        // Delete the newest two files on disk -> reopening passes over them and opens note-21.md, then note-20.md.
        try? fm.removeItem(at: files[22])
        try? fm.removeItem(at: files[21])
        let firstBack = ClosedTabs.shared.reopen(front: winOther)
        let secondBack = ClosedTabs.shared.reopen(front: winOther)
        expect(firstBack == files[20] && secondBack == files[19],
               "reopening passes over files that have gone and returns the one before in LIFO order",
               "got \(firstBack?.lastPathComponent ?? "nil"), \(secondBack?.lastPathComponent ?? "nil")")
    }

    /// Workspace name on top: title ("Folders" when unsaved, nil when empty, workspace name when saved),
    /// menu rows (saved list with open ticked, New Workspace…, Save Workspace…, Rename…/Delete… for open),
    /// name validation (rejects taken name), switch-in-place prompt and live two-tab switch, rename and delete,
    /// no longer a list section heading, and Start window's New Workspace… button.
    static func checkWorkspaceSwitcher() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("hashbrown-ws-switch-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        let folderA = root.appendingPathComponent("alpha", isDirectory: true)
        let folderB = root.appendingPathComponent("beta", isDirectory: true)
        try? fm.createDirectory(at: folderA, withIntermediateDirectories: true)
        try? fm.createDirectory(at: folderB, withIntermediateDirectories: true)
        let file1 = folderA.appendingPathComponent("one.md")
        let file2 = folderA.appendingPathComponent("two.md")
        try? Data("# One\n".utf8).write(to: file1)
        try? Data("# Two\n".utf8).write(to: file2)
        try? Data("# Beta\n".utf8).write(to: folderB.appendingPathComponent("beta.md"))
        let savedBefore = AppState.shared.workspaces
        defer {
            for ws in AppState.shared.workspaces where !savedBefore.contains(where: { $0.name == ws.name }) {
                if let name = ws.name { AppState.shared.deleteWorkspace(named: name) }
            }
            for ws in savedBefore { AppState.shared.saveWorkspace(ws) }
            FolderTrees.shared.forget(folderA)
            FolderTrees.shared.forget(folderB)
            try? fm.removeItem(at: SidebarRecord.file(for: folderA))
            try? fm.removeItem(at: SidebarRecord.file(for: folderB))
            try? fm.removeItem(at: root)
        }

        let empty = Workspace()
        var unsaved = Workspace(); unsaved.folders = [folderA]
        var alpha = Workspace(); alpha.name = "Alpha"; alpha.folders = [folderA]
        var beta = Workspace(); beta.name = "Beta"; beta.folders = [folderB]

        expect(WorkspaceMenu.title(for: empty) == nil && WorkspaceMenu.title(for: unsaved) == "Folders" && WorkspaceMenu.title(for: alpha) == "Alpha",
               "the sidebar workspace header shows the workspace name, Folders when unsaved, and nothing with no folders",
               "empty=\(String(describing: WorkspaceMenu.title(for: empty))), unsaved=\(String(describing: WorkspaceMenu.title(for: unsaved))), alpha=\(String(describing: WorkspaceMenu.title(for: alpha)))")

        let rowsUnsaved = WorkspaceMenu.rows(for: unsaved, saved: [alpha, beta])
        expect(rowsUnsaved == [.saved(name: "Alpha", ticked: false), .saved(name: "Beta", ticked: false), .divider, .newWorkspace, .saveWorkspace(enabled: true)],
               "for unsaved folders, the workspace menu lists saved workspaces unticked, New Workspace…, and Save Workspace… without Rename or Delete",
               "\(rowsUnsaved)")

        let rowsOpen = WorkspaceMenu.rows(for: alpha, saved: [alpha, beta])
        expect(rowsOpen == [.saved(name: "Alpha", ticked: true), .saved(name: "Beta", ticked: false), .divider, .newWorkspace, .saveWorkspace(enabled: true), .divider, .rename("Alpha"), .delete("Alpha")],
               "for an open saved workspace, the menu ticks it and includes Rename… and Delete…",
               "\(rowsOpen)")

        let rowsNoSaved = WorkspaceMenu.rows(for: unsaved, saved: [])
        expect(rowsNoSaved == [.newWorkspace, .saveWorkspace(enabled: true)],
               "with no saved workspaces, the menu has no leading divider", "\(rowsNoSaved)")

        // Name dialog validation: rejects blank and taken names, allows own name on rename.
        expect(Workspace.validateName("  ", existing: [alpha, beta]) == .failure(.empty)
               && Workspace.validateName("Alpha", existing: [alpha, beta]) == .failure(.taken("Alpha"))
               && Workspace.validateName("  Gamma ", existing: [alpha, beta]) == .success("Gamma")
               && Workspace.validateName("Beta", existing: [alpha, beta], allowing: "Alpha") == .failure(.taken("Beta"))
               && Workspace.validateName("Alpha", existing: [alpha, beta], allowing: "Alpha") == .success("Alpha"),
               "the workspace name dialog rejects blank and taken names and never replaces a saved workspace",
               "Alpha=\(Workspace.validateName("Alpha", existing: [alpha, beta]))")

        // Unsaved-folder prompt on switch in place.
        expect(WorkspaceSwitch.needsPrompt(from: unsaved, to: alpha)
               && !WorkspaceSwitch.needsPrompt(from: alpha, to: beta)
               && !WorkspaceSwitch.needsPrompt(from: empty, to: alpha)
               && WorkspaceSwitch.buttonTitles == ["Save…", "Don’t Save", "Cancel"],
               "switching away from unsaved folders asks Save…, Don’t Save, Cancel; switching from a saved or empty workspace does not",
               "unsaved=\(WorkspaceSwitch.needsPrompt(from: unsaved, to: alpha)), saved=\(WorkspaceSwitch.needsPrompt(from: alpha, to: beta))")

        // Live two-tab window: header above search field (not a list section), switch in place keeps tabs and updates both,
        // rename keeps linked, delete unlinks to "Folders".
        AppState.shared.saveWorkspace(alpha)
        AppState.shared.saveWorkspace(beta)
        func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
            guard let view else { return [] }
            return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
        }
        func settle(_ windows: [NSWindow], until done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.05)); windows.forEach { $0.layoutIfNeeded() } } while !done() && Date() < end
            finishQueuedWork()
        }
        autoreleasepool {
            SidebarOpen.handoff[file1] = WindowTabs.Sidebar(shown: true, workspace: alpha)
            let host1 = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "# One\n")), fileURL: file1))
            let win1 = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 820, height: 640),
                                styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            win1.isReleasedWhenClosed = false
            win1.contentView = host1
            settle([win1]) { views(TabsHook.self, in: host1).first?.tabs.sidebar != nil }
            let host2 = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "# Two\n")), fileURL: file2))
            let win2 = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 820, height: 640),
                                styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            win2.isReleasedWhenClosed = false
            win2.contentView = host2
            defer {
                win2.tabGroup?.removeWindow(win2)
                win1.close(); win1.contentView = nil; win1.toolbar = nil
                win2.close(); win2.contentView = nil; win2.toolbar = nil
            }
            settle([win1, win2]) { views(TabsHook.self, in: host2).first?.tabs.sidebar != nil }
            guard let tabs1 = views(TabsHook.self, in: host1).first?.tabs,
                  let tabs2 = views(TabsHook.self, in: host2).first?.tabs,
                  let page1 = views(HBTextView.self, in: host1).first?.page else {
                return expect(false, "two-tab workspace window initialized")
            }
            win1.addTabbedWindow(win2, ordered: .above)
            settle([win1, win2]) { tabs2.read(); return tabs2.sidebar?.get().workspace == alpha }

            // Workspace header menu sits above the search field; workspace name is not a section header row in the outline.
            let searchField = views(NSTextField.self, in: host1).first { $0.placeholderString == "Search folders and files" }
            let wsHeader = searchField.flatMap { search in
                let top = search.convert(search.bounds, to: nil).maxY
                return views(WorkspaceHeaderButton.self, in: host1).first { $0.convert($0.bounds, to: nil).minY >= top - 2 }
            }
            let wsMenu = wsHeader?.buildMenu()
            let wsMenuSummary = wsMenu?.items.map { item -> String in
                if item.isSeparatorItem { return "---" }
                return (item.state == .on ? "✓ " : "") + item.title + (item.isEnabled ? "" : " (disabled)")
            } ?? []
            let outline = views(NSOutlineView.self, in: host1).first { $0.window != nil && $0.visibleRect.width > 0 }
            // `alpha` is collapsed (expanded is empty), so with no workspace section heading there is only its 1 row.
            let rows = outline?.numberOfRows ?? -1
            expect(wsHeader != nil && wsHeader?.accessibilityRole() == .menuButton && wsHeader?.accessibilityLabel() == "Workspace, Alpha"
                   && wsMenuSummary == ["✓ Alpha", "Beta", "---", "New Workspace…", "Save Workspace…", "---", "Rename…", "Delete…"]
                   && rows == 1,
                   "the workspace menu sits above the search field and the workspace name is no longer a section heading in the list",
                   "wsHeader=\(wsHeader != nil), role=\(String(describing: wsHeader?.accessibilityRole())), label=\(String(describing: wsHeader?.accessibilityLabel())), menu=\(wsMenuSummary), outlineRows=\(rows)")

            // Switch in place to Beta: tabs stay, both tabs take Beta, page1.workspaceFolders updates.
            tabs1.switchWorkspace?(beta)
            settle([win1, win2]) { tabs1.sidebar?.get().workspace == beta && tabs2.sidebar?.get().workspace == beta && page1.workspaceFolders == [folderB] }
            expect(win1.tabGroup?.windows.count == 2 && tabs1.sidebar?.get().workspace == beta && tabs2.sidebar?.get().workspace == beta && page1.workspaceFolders == [folderB],
                   "switching workspace in place updates the sidebar in every tab of the window while keeping the tabs open",
                   "tabs=\(win1.tabGroup?.windows.count ?? 0), t1=\(String(describing: tabs1.sidebar?.get().workspace.name)), t2=\(String(describing: tabs2.sidebar?.get().workspace.name))")

            // Rename Beta -> Beta 2: stays linked (does not become unnamed), and refuses renaming onto Alpha.
            expect(!AppState.shared.renameWorkspace(from: "Beta", to: "Alpha"), "renaming onto an existing workspace name is refused")
            let renamed = AppState.shared.renameWorkspace(from: "Beta", to: "Beta 2")
            settle([win1, win2]) { tabs1.sidebar?.get().workspace.name == "Beta 2" }
            expect(renamed && tabs1.sidebar?.get().workspace.name == "Beta 2" && AppState.shared.workspaces.contains { $0.name == "Beta 2" },
                   "renaming the open workspace updates the saved list and keeps the window linked under the new name",
                   "renamed=\(renamed), open=\(String(describing: tabs1.sidebar?.get().workspace.name))")

            // Deleting Beta 2 closes this window: at the end, once the window's other checks are done.

            // Item 9: workspace header name aligns with the search field's left edge, chevron after it, for short and long names.
            @MainActor func headerMetrics(for name: String) -> (label: String?, nameRect: NSRect, chevronRect: NSRect, inkMinX: CGFloat, inkMaxX: CGFloat, capsuleLeft: CGFloat, capsuleRight: CGFloat, sidebarWidth: CGFloat)? {
                var ws = Workspace()
                ws.name = name
                ws.folders = [folderA]
                tabs1.switchWorkspace?(ws)
                settle([win1, win2]) { tabs1.sidebar?.get().workspace.name == name }
                win1.layoutIfNeeded()
                host1.layoutSubtreeIfNeeded()
                guard let search = views(NSTextField.self, in: host1).first(where: { $0.placeholderString == "Search folders and files" }),
                      let divider = views(PaneDividerView.self, in: host1).min(by: { $0.convert($0.bounds, to: host1).minX < $1.convert($1.bounds, to: host1).minX }) else { return nil }
                let sidebarWidth = divider.convert(divider.bounds, to: host1).minX
                let searchTopInWindow = search.convert(search.bounds, to: nil).maxY
                let searchInHost = search.convert(search.bounds, to: host1)
                guard let bitmap = host1.bitmapImageRepForCachingDisplay(in: host1.bounds) else { return nil }
                host1.cacheDisplay(in: host1.bounds, to: bitmap)
                let scale = CGFloat(bitmap.pixelsWide) / host1.bounds.width
                let bg = bitmap.colorAt(x: Int(2 * scale), y: Int((TopBar.height + 2) * scale))?.usingColorSpace(.deviceRGB)
                func inkSpan(yFrom: CGFloat, yTo: CGFloat, threshold: CGFloat) -> (CGFloat, CGFloat) {
                    var lo = CGFloat.infinity, hi: CGFloat = -1
                    let y0 = max(0, Int(yFrom * scale))
                    let y1 = min(bitmap.pixelsHigh, Int(yTo * scale))
                    let x1 = min(bitmap.pixelsWide, Int(sidebarWidth * scale))
                    guard let bg else { return (lo, hi) }
                    for px in 0..<x1 {
                        for py in y0..<y1 {
                            guard let c = bitmap.colorAt(x: px, y: py)?.usingColorSpace(.deviceRGB) else { continue }
                            let diff = max(abs(c.redComponent - bg.redComponent), abs(c.greenComponent - bg.greenComponent), abs(c.blueComponent - bg.blueComponent))
                            if diff > threshold {
                                let pt = CGFloat(px) / scale
                                if pt < lo { lo = pt }
                                if pt > hi { hi = pt }
                                break
                            }
                        }
                    }
                    return (lo, hi)
                }
                let (inkMin, inkMax) = inkSpan(yFrom: TopBar.height + 1, yTo: TopBar.height + 28, threshold: 0.08)
                let (capsuleLeft, capsuleRight) = inkSpan(yFrom: searchInHost.minY, yTo: searchInHost.maxY, threshold: 0.04)
                if let header = views(WorkspaceHeaderButton.self, in: host1).first(where: { $0.convert($0.bounds, to: nil).minY >= searchTopInWindow - 2 }) {
                    let titleRect = header.titleLabel.convert(header.titleLabel.bounds, to: host1)
                    let chevronRect = header.chevronView.convert(header.chevronView.bounds, to: host1)
                    return (header.accessibilityLabel(), titleRect, chevronRect, inkMin, inkMax, capsuleLeft, capsuleRight, sidebarWidth)
                }
                return nil
            }
            if let shortM = headerMetrics(for: "Beta") {
                let nameAligned = abs(shortM.nameRect.minX - shortM.capsuleLeft) <= 4 && shortM.inkMinX >= shortM.capsuleLeft - 2 && shortM.inkMinX <= shortM.capsuleLeft + 6
                let chevronAfter = shortM.chevronRect.width > 0 && shortM.chevronRect.minX >= shortM.nameRect.maxX - 1 && shortM.chevronRect.maxX <= shortM.capsuleRight + 2
                expect(nameAligned && chevronAfter && shortM.label == "Workspace, Beta",
                       "a short workspace name starts at the search field's left edge with its chevron after it",
                       "label=\(String(describing: shortM.label)), name=\(shortM.nameRect), chevron=\(shortM.chevronRect), ink=\(shortM.inkMinX)...\(shortM.inkMaxX), capsule=\(shortM.capsuleLeft)...\(shortM.capsuleRight)")
            } else {
                expect(false, "a short workspace name starts at the search field's left edge with its chevron after it", "no header found")
            }
            let longName = "A workspace with quite a long name that truncates"
            if let longM = headerMetrics(for: longName) {
                let nameAligned = abs(longM.nameRect.minX - longM.capsuleLeft) <= 4 && longM.inkMinX >= longM.capsuleLeft - 2 && longM.inkMinX <= longM.capsuleLeft + 6
                let chevronAfter = longM.chevronRect.width > 0 && longM.chevronRect.minX >= longM.nameRect.maxX - 1 && longM.chevronRect.maxX <= longM.capsuleRight + 2
                expect(nameAligned && chevronAfter && longM.label == "Workspace, \(longName)",
                       "a long workspace name starts at the search field's left edge and keeps its chevron after it",
                       "label=\(String(describing: longM.label)), name=\(longM.nameRect), chevron=\(longM.chevronRect), ink=\(longM.inkMinX)...\(longM.inkMaxX), capsule=\(longM.capsuleLeft)...\(longM.capsuleRight)")
            } else {
                expect(false, "a long workspace name starts at the search field's left edge and keeps its chevron after it", "no header found")
            }

            // Clicking the header's padding opens the menu without stealing first responder (the caret) from the page.
            let panel = NSPanel(contentRect: NSRect(x: -10000, y: -10000, width: 320, height: 200),
                                styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            let container = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
            let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 140))
            let header = WorkspaceHeaderButton()
            header.title = "Beta"
            header.frame = NSRect(x: 6, y: 160, width: header.preferredWidth, height: WorkspaceHeaderButton.height)
            header.layoutSubtreeIfNeeded()
            var menuOpened = 0
            header.presentMenu = { _, _, _ in menuOpened += 1 }
            container.addSubview(editor)
            container.addSubview(header)
            panel.contentView = container
            defer { panel.orderOut(nil); panel.contentView = nil; panel.close() }
            panel.orderFrontRegardless()
            panel.makeKey()
            panel.makeFirstResponder(editor)
            // Land the click on the header's leading 4pt padding (outside titleLabel and chevronView).
            let padPoint = header.convert(NSPoint(x: 1, y: 2), to: nil)
            if let down = NSEvent.mouseEvent(with: .leftMouseDown, location: padPoint, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
                NSApp.sendEvent(down)
            }
            expect(menuOpened == 1 && panel.firstResponder === editor,
                   "clicking the workspace header's padding opens its menu without taking the caret from the page",
                   "menuOpened=\(menuOpened), responder=\(String(describing: panel.firstResponder))")

            // Delete the workspace the window shows: both its tabs close, as each one's Close would. It stayed open,
            // as "Folders" (the owner, 2026-12-09).
            if let beta2 = AppState.shared.workspaces.first(where: { $0.name == "Beta 2" }) { tabs1.switchWorkspace?(beta2) }
            settle([win1, win2]) { tabs1.sidebar?.get().workspace.name == "Beta 2" && tabs2.sidebar?.get().workspace.name == "Beta 2" }
            let closing = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)
            var closed: [NSWindow] = []
            let watch = closing.sink { note in if let window = note.object as? NSWindow, window === win1 || window === win2 { closed.append(window) } }
            AppState.shared.deleteWorkspace(named: "Beta 2")
            settle([win1, win2]) { closed.count == 2 }
            watch.cancel()
            expect(closed.count == 2 && !AppState.shared.workspaces.contains { $0.name == "Beta 2" },
                   "deleting the open workspace takes it from the saved list and closes both tabs of its window", "closed \(closed.count) of 2")
        }
        autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

        // Start window offers New Workspace… beside Open Folder…
        let startActions = StartPane.Action.allCases.map(\.rawValue)
        expect(startActions == ["New Document", "Open File…", "Open Folder…", "New Workspace…"],
               "the start window includes New Workspace… beside Open Folder…", "\(startActions)")
    }

    /// Saves cropped off-screen pictures of the sidebar's top with a short name ("Folders") and a long name
    /// in both dark and light themes (`--workspace-header-pictures <folder>`).
    static func workspaceHeaderPictures(to folder: String) -> Bool {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let root = fm.temporaryDirectory.appendingPathComponent("hashbrown-ws-pic-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        let sample = root.appendingPathComponent("alpha", isDirectory: true)
        try? fm.createDirectory(at: sample, withIntermediateDirectories: true)
        let file = sample.appendingPathComponent("first.md")
        try? Data("# First\n\nThe first page.\n".utf8).write(to: file)
        let savedLight = AppState.shared.lightTheme
        let savedDark = AppState.shared.darkTheme
        let savedAppearance = AppState.shared.appearance
        let savedWorkspaces = AppState.shared.workspaces
        let longTitle = "A workspace with quite a long name that truncates"
        var longSaved = Workspace()
        longSaved.name = longTitle
        longSaved.folders = [sample]
        longSaved.expanded = [sample]
        AppState.shared.saveWorkspace(longSaved)
        defer {
            AppState.shared.lightTheme = savedLight
            AppState.shared.darkTheme = savedDark
            AppState.shared.appearance = savedAppearance
            for ws in AppState.shared.workspaces where !savedWorkspaces.contains(where: { $0.name == ws.name }) {
                if let name = ws.name { AppState.shared.deleteWorkspace(named: name) }
            }
            for ws in savedWorkspaces { AppState.shared.saveWorkspace(ws) }
            FolderTrees.shared.forget(sample)
            try? fm.removeItem(at: SidebarRecord.file(for: sample))
            try? fm.removeItem(at: root)
        }
        AppState.shared.lightTheme = "everforest"
        AppState.shared.darkTheme = "synthwave-84"

        let cases: [(slug: String, name: String?)] = [
            ("short", nil),
            ("long", longTitle)
        ]
        var written = true
        for dark in [true, false] {
            AppState.shared.appearance = dark ? .dark : .paper
            for item in cases {
                autoreleasepool {
                    var ws = Workspace()
                    ws.name = item.name
                    ws.folders = [sample]
                    ws.expanded = [sample]
                    SidebarOpen.handoff[file] = WindowTabs.Sidebar(shown: true, workspace: ws, width: 240)
                    let hosting = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "# First\n\nThe first page.\n")), fileURL: file))
                    let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 820, height: 640),
                                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    window.contentView = hosting
                    defer { window.close(); window.contentView = nil; window.toolbar = nil }
                    let end = Date().addingTimeInterval(5)
                    while FolderTrees.shared.trees[sample]?.files.count != 1 && Date() < end {
                        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                    }
                    for _ in 0..<4 {
                        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                        window.layoutIfNeeded()
                        hosting.layoutSubtreeIfNeeded()
                    }
                    // Crop the top of the sidebar (full 240pt sidebar + edge of page, 260pt tall).
                    let crop = NSRect(x: 0, y: 0, width: 320, height: 260)
                    guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: crop) else { written = false; return }
                    hosting.cacheDisplay(in: crop, to: bitmap)
                    let filename = "workspace-header-\(item.slug)-\(dark ? "dark" : "light").png"
                    guard let png = bitmap.representation(using: .png, properties: [:]),
                          (try? png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(filename))) != nil else {
                        written = false
                        return
                    }
                    print(filename)
                }
            }
        }
        return written
    }

    /// Pinned files: pin, unpin, preserved pin order, saved workspace keeping them, missing file omitted and
    /// restored when it returns, sidebar search finding outside pinned files by name, shared across tabs, and
    /// opening a pinned file from outside the workspace's folders in the tab.
    static func checkPinnedFiles() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("hashbrown-pins-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        let folder = root.appendingPathComponent("project", isDirectory: true)
        let sub = folder.appendingPathComponent("docs", isDirectory: true)
        let outside = root.appendingPathComponent("loose", isDirectory: true)
        try? fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try? fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let f1 = folder.appendingPathComponent("readme.md")
        let f2 = sub.appendingPathComponent("guide.md")
        let f3 = outside.appendingPathComponent("brief.md")
        try? Data("# Readme\n".utf8).write(to: f1)
        try? Data("# Guide\n".utf8).write(to: f2)
        try? Data("# Outside Brief\n".utf8).write(to: f3)
        let savedBefore = AppState.shared.workspaces
        defer {
            for ws in AppState.shared.workspaces where !savedBefore.contains(where: { $0.name == ws.name }) {
                if let name = ws.name { AppState.shared.deleteWorkspace(named: name) }
            }
            for ws in savedBefore { AppState.shared.saveWorkspace(ws) }
            FolderTrees.shared.forget(folder)
            try? fm.removeItem(at: SidebarRecord.file(for: folder))
            try? fm.removeItem(at: root)
        }

        var ws = Workspace()
        ws.name = "Pinned Test"
        ws.folders = [folder]
        ws.pin(f2)
        ws.pin(f3)
        ws.pin(f1)
        // Re-pinning an existing file does not duplicate or change order.
        ws.pin(f2)
        expect(ws.pinned == [f2, f3, f1] && ws.isPinned(f2) && ws.isPinned(f3) && ws.isPinned(f1),
               "pinning keeps exact pin order without duplicates", "\(ws.pinned.map(\.lastPathComponent))")

        ws.unpin(f3)
        expect(ws.pinned == [f2, f1] && !ws.isPinned(f3) && ws.isPinned(f2),
               "unpin removes only that file and keeps the rest in order", "\(ws.pinned.map(\.lastPathComponent))")
        ws.pin(f3)
        expect(ws.pinned == [f2, f1, f3], "re-pinning puts the file at the end in the new pin order", "\(ws.pinned.map(\.lastPathComponent))")

        // Saved workspace keeps pinned files across save and read.
        AppState.shared.saveWorkspace(ws)
        let reloaded = AppState.shared.workspaces.first { $0.name == "Pinned Test" }
        expect(reloaded?.pinned == [f2, f1, f3], "a saved workspace keeps its pinned files in order",
               "\(String(describing: reloaded?.pinned.map(\.lastPathComponent)))")

        // Folder labels: relative inside workspace folder, ~-abbreviated outside.
        expect(ws.pinnedFolder(of: f2) == "project/docs" && ws.pinnedFolder(of: f1) == "project" && ws.pinnedFolder(of: f3).hasSuffix("/loose"),
               "a pinned row shows its folder quieter after its name, relative inside the workspace or its folder outside",
               "f2=\(ws.pinnedFolder(of: f2)), f1=\(ws.pinnedFolder(of: f1)), f3=\(ws.pinnedFolder(of: f3))")

        // Sidebar search finds a pinned file from outside the workspace's folders by name.
        expect(ws.visiblePinned(matching: "brief") == [f3] && ws.visiblePinned(matching: "zzz").isEmpty,
               "sidebar search finds pinned files from outside the folders by name",
               "\(ws.visiblePinned(matching: "brief").map(\.lastPathComponent))")

        // Missing file is left out of visiblePinned and comes back in place when it returns.
        try? fm.removeItem(at: f1)
        expect(ws.visiblePinned() == [f2, f3] && ws.pinned == [f2, f1, f3],
               "a missing pinned file is left out of the Pinned section without forgetting it",
               "visible=\(ws.visiblePinned().map(\.lastPathComponent))")
        try? Data("# Readme\n".utf8).write(to: f1)
        expect(ws.visiblePinned() == [f2, f1, f3],
               "when a missing pinned file returns, it comes back in its original place",
               "visible=\(ws.visiblePinned().map(\.lastPathComponent))")

        // Clicking a pinned file that is also visible in an open folder keeps the highlight on its Pinned row;
        // unpinning it moves the highlight to the folder tree row.
        let keptPinned = SidebarRowID.shownCurrent(for: f1, selection: .pinned(f1), isVisible: { $0 == f1 }, shownPinned: [f2, f1, f3])
        let afterUnpin = SidebarRowID.shownCurrent(for: f1, selection: .pinned(f1), isVisible: { $0 == f1 }, shownPinned: [f2, f3])
        let keptTree = SidebarRowID.shownCurrent(for: f1, selection: .item(f1), isVisible: { $0 == f1 }, shownPinned: [f2, f1, f3])
        expect(keptPinned == .pinned(f1) && afterUnpin == .item(f1) && keptTree == .item(f1),
               "clicking a pinned file keeps the highlight on its Pinned row even when its folder is open",
               "keptPinned=\(String(describing: keptPinned)), afterUnpin=\(String(describing: afterUnpin)), keptTree=\(String(describing: keptTree))")

        // An outside pin can fill a blank tab, but must not replace another pin.
        let win = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        let doc = ReadingDocument()
        doc.fileURL = nil
        doc.addWindowController(NSWindowController(window: win))
        NSDocumentController.shared.addDocument(doc)
        defer { NSDocumentController.shared.removeDocument(doc); win.close() }
        let openedHere = SidebarOpen.open(f3, from: win, newTab: false)
        expect(openedHere && doc.fileURL == f3 && doc.read == Data("# Outside Brief\n".utf8),
               "a pinned file from outside the workspace’s folders fills a blank tab",
               "opened=\(openedHere), url=\(doc.fileURL?.lastPathComponent ?? "nil")")
        let originalOpen = SidebarOpen.openDocument
        var requested: URL?
        SidebarOpen.openDocument = { url, done in requested = url; done(nil, nil) }
        SidebarOpen.open(f1, from: win, newTab: false)
        SidebarOpen.openDocument = originalOpen
        expect(requested == f1 && doc.fileURL == f3, "opening another pin keeps the active pinned file")

        // Live sidebar renders Pinned section above the folders and syncs pins across tabs of the window.
        func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
            guard let view else { return [] }
            return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
        }
        func settle(_ windows: [NSWindow], until done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.05)); windows.forEach { $0.layoutIfNeeded() } } while !done() && Date() < end
            finishQueuedWork()
        }
        autoreleasepool {
            SidebarOpen.handoff[f1] = WindowTabs.Sidebar(shown: true, workspace: ws)
            let host1 = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "# Readme\n")), fileURL: f1))
            let win1 = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 820, height: 640),
                                styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            win1.isReleasedWhenClosed = false
            win1.contentView = host1
            settle([win1]) { views(TabsHook.self, in: host1).first?.tabs.sidebar != nil }
            let host2 = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "# Guide\n")), fileURL: f2))
            let win2 = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 820, height: 640),
                                styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            win2.isReleasedWhenClosed = false
            win2.contentView = host2
            defer {
                win2.tabGroup?.removeWindow(win2)
                win1.close(); win1.contentView = nil; win1.toolbar = nil
                win2.close(); win2.contentView = nil; win2.toolbar = nil
            }
            settle([win1, win2]) { views(TabsHook.self, in: host2).first?.tabs.sidebar != nil }
            guard let tabs1 = views(TabsHook.self, in: host1).first?.tabs,
                  let tabs2 = views(TabsHook.self, in: host2).first?.tabs else {
                return expect(false, "pinned two-tab window initialized")
            }
            win1.addTabbedWindow(win2, ordered: .above)
            settle([win1, win2]) { tabs2.read(); return tabs2.sidebar?.get().workspace.pinned == [f2, f1, f3] }
            let outline = views(NSOutlineView.self, in: host1).first { $0.window != nil && $0.visibleRect.width > 0 }
            // With `folder` collapsed (1 row) plus Pinned section header (1) + 3 pinned rows = 5 rows.
            expect(tabs1.sidebar?.get().workspace.pinned == [f2, f1, f3] && tabs2.sidebar?.get().workspace.pinned == [f2, f1, f3] && (outline?.numberOfRows ?? 0) >= 5,
                   "every tab of the window shows the same Pinned section above the folders",
                   "tab2Pins=\(tabs2.sidebar?.get().workspace.pinned.count ?? -1), outlineRows=\(outline?.numberOfRows ?? -1)")
        }
        autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    /// New from Template…: lists only Markdown files from the templates folder sorted in Finder order without `.md`,
    /// returns empty when no folder is set or the folder is gone, persists the folder in UserDefaults.hashbrown,
    /// copies the template's exact bytes byte-for-byte, never overwrites a taken name, and opens the non-empty
    /// created file in Edit.
    static func checkTemplates() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("hashbrown-templates-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        let tplDir = root.appendingPathComponent("templates", isDirectory: true)
        let destDir = root.appendingPathComponent("notes", isDirectory: true)
        try? fm.createDirectory(at: tplDir.appendingPathComponent("nested.md", isDirectory: true), withIntermediateDirectories: true)
        try? fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        let priorFolder = AppState.shared.templatesFolder
        defer {
            AppState.shared.templatesFolder = priorFolder
            try? fm.removeItem(at: root)
        }

        // Before a folder is chosen -> empty list.
        expect(Templates.list(in: nil).isEmpty, "before a templates folder is chosen, the template list is empty")

        // Mixed files: only visible Markdown files (not txt, json, png, hidden .md, or directory named .md), sorted.
        let meetingBytes = Data("# Meeting Notes\r\n\r\n- [ ] Action item  \r\n".utf8)
        let meeting = tplDir.appendingPathComponent("Meeting Notes.md")
        let note10 = tplDir.appendingPathComponent("Note 10.md")
        let note2 = tplDir.appendingPathComponent("Note 2.markdown")
        let hidden = tplDir.appendingPathComponent(".secret.md")
        let plain = tplDir.appendingPathComponent("ignore.txt")
        let json = tplDir.appendingPathComponent("data.json")
        try? meetingBytes.write(to: meeting)
        try? Data("# 10\n".utf8).write(to: note10)
        try? Data("# 2\n".utf8).write(to: note2)
        try? Data("# Hidden\n".utf8).write(to: hidden)
        try? Data("plain\n".utf8).write(to: plain)
        try? Data("{}\n".utf8).write(to: json)

        let listed = Templates.list(in: tplDir)
        expect(listed.map(\.name) == ["Meeting Notes", "Note 2", "Note 10"],
               "templates lists only Markdown files sorted in Finder order without their extension",
               "\(listed.map(\.name))")

        // Settings persistence through UserDefaults.hashbrown.
        AppState.shared.templatesFolder = tplDir
        expect(UserDefaults.hashbrown.string(forKey: AppState.templatesFolderKey) == tplDir.standardizedFileURL.path,
               "the templates folder is stored in the app's settings (UserDefaults.hashbrown)",
               "\(String(describing: UserDefaults.hashbrown.string(forKey: AppState.templatesFolderKey)))")

        // Creating from a template copies its bytes byte-for-byte, including CRLF and trailing spaces.
        let made = try? Workspace.create("weekly/sync", in: destDir, from: meeting)
        let actualBytes = made.flatMap { try? Data(contentsOf: $0) }
        expect(made?.path == destDir.appendingPathComponent("weekly/sync.md").path && actualBytes == meetingBytes,
               "creating from a template writes the template's exact bytes byte for byte",
               "made=\(String(describing: made?.path)), bytes=\(actualBytes?.count ?? -1) vs \(meetingBytes.count)")

        // Taken name: never overwrites an existing file.
        let taken = destDir.appendingPathComponent("taken.md")
        let original = Data("keep me\n".utf8)
        try? original.write(to: taken)
        expect((try? Workspace.create("taken", in: destDir, from: meeting)) == nil && (try? Data(contentsOf: taken)) == original,
               "a taken name makes nothing and keeps the existing file's bytes")

        // Non-empty file created from a template opens in Edit (both in a new tab and in a reused blank tab).
        if let made {
            let text = String(decoding: meetingBytes, as: UTF8.self)
            func pageText(_ view: NSView) -> HBTextView? { (view as? HBTextView) ?? view.subviews.lazy.compactMap(pageText).first }
            autoreleasepool {
                let oldOpen = SidebarOpen.openDocument
                SidebarOpen.openDocument = { _, _ in }
                _ = SidebarOpen.openNewFile(made, from: nil, current: nil, hasText: true)
                SidebarOpen.openDocument = oldOpen
                let hosting = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: text)), fileURL: made))
                let win = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 700, height: 500),
                                   styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                win.isReleasedWhenClosed = false
                win.contentView = hosting
                defer { win.close(); win.contentView = nil; win.toolbar = nil }
                let end = Date().addingTimeInterval(3)
                while pageText(hosting)?.page?.fileURL != made && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
                finishQueuedWork()
                expect(pageText(hosting)?.page?.editing == true,
                       "a non-empty file created from a template opens in Edit",
                       "editing=\(String(describing: pageText(hosting)?.page?.editing))")
            }

            // Reusing a blank Untitled tab for a non-empty template file also opens in Edit.
            let secondMade = try? Workspace.create("weekly/sync-2", in: destDir, from: meeting)
            if let secondMade {
                autoreleasepool {
                    let blankHost = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "")), fileURL: nil))
                    let blankWin = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 700, height: 500),
                                            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                    blankWin.isReleasedWhenClosed = false
                    blankWin.contentView = blankHost
                    defer { blankWin.close(); blankWin.contentView = nil; blankWin.toolbar = nil }
                    finishQueuedWork()
                    SidebarOpen.picked.insert(secondMade)
                    SidebarOpen.markOpenInEdit(secondMade)
                    blankHost.rootView = DocumentView(document: .constant(HashbrownDocument(text: text)), fileURL: secondMade)
                    let end2 = Date().addingTimeInterval(3)
                    while pageText(blankHost)?.page?.fileURL != secondMade && Date() < end2 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
                    finishQueuedWork()
                    expect(pageText(blankHost)?.page?.editing == true,
                           "and when a template file takes a blank Untitled tab, it opens in Edit too",
                           "editing=\(String(describing: pageText(blankHost)?.page?.editing))")
                }
            }

            // A new file with nothing in it opens in Edit once: written, saved, closed and picked again, it is
            // for reading (seen on the test Mac, 2026-12-09: it came back in Edit).
            if let empty = try? Workspace.create("fresh", in: destDir), let other = try? Workspace.create("other", in: destDir) {
                autoreleasepool {
                    let host = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "")), fileURL: nil))
                    let win = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 700, height: 500),
                                       styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                    win.isReleasedWhenClosed = false
                    win.contentView = host
                    defer { win.close(); win.contentView = nil; win.toolbar = nil }
                    finishQueuedWork()
                    @MainActor func show(_ words: String, _ url: URL) {
                        SidebarOpen.picked.insert(url)
                        host.rootView = DocumentView(document: .constant(HashbrownDocument(text: words)), fileURL: url)
                        let end = Date().addingTimeInterval(3)
                        while pageText(host)?.page?.fileURL != url && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
                        finishQueuedWork()
                    }
                    SidebarOpen.markOpenInEdit(empty)
                    show("", empty)
                    let first = pageText(host)?.page?.editing
                    show("Other words\n", other)
                    show("Hello there\n", empty)
                    expect(first == true && pageText(host)?.page?.editing == false,
                           "a new empty file opens in Edit once: with words in it and picked again, it opens for reading",
                           "first=\(String(describing: first)) again=\(String(describing: pageText(host)?.page?.editing))")
                }
                // The same for a new file that opened in a tab of its own.
                autoreleasepool {
                    SidebarOpen.markOpenInEdit(other)
                    let host = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "")), fileURL: other))
                    let win = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 700, height: 500),
                                       styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
                    win.isReleasedWhenClosed = false
                    win.contentView = host
                    defer { win.close(); win.contentView = nil; win.toolbar = nil }
                    let end = Date().addingTimeInterval(3)
                    while pageText(host)?.page?.fileURL != other && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
                    finishQueuedWork()
                    expect(pageText(host)?.page?.editing == true && !SidebarOpen.consumeOpenInEdit(other),
                           "and one that opened in a tab of its own has used its mark up")
                }
            }
            autoreleasepool { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        }

        // Templates folder that has gone -> empty list, no crash.
        try? fm.removeItem(at: tplDir)
        expect(Templates.list(in: tplDir).isEmpty, "when the templates folder is gone, the list is empty")
    }

    /// A document that reads its file as the app's does (`HashbrownDocument.init(configuration:)`).
    final class ReadingDocument: NSDocument {
        var read = Data()
        var shown = false
        override func showWindows() { shown = true }
        override func read(from wrapper: FileWrapper, ofType typeName: String) throws {
            guard wrapper.isRegularFile, let data = wrapper.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
            read = data
        }
    }

    /// A link to a file, picked in the sidebar, shows the file in the tab. (AppKit hands a document the link
    /// itself, and reading that raised inside the click: the window then answered no click at all. Seen on the
    /// owner's Mac, 2026-12-09, with an AGENTS.md that links to another file.)
    static func checkALinkOpensItsFile() {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("hashbrown-link-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let (real, link) = (folder.appendingPathComponent("real.md"), folder.appendingPathComponent("link.md"))
        try? Data("# Real\n".utf8).write(to: real)
        try? fm.createSymbolicLink(at: link, withDestinationURL: real)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let document = ReadingDocument()
        document.addWindowController(NSWindowController(window: window))
        NSDocumentController.shared.addDocument(document)
        defer { NSDocumentController.shared.removeDocument(document); window.close() }
        let here = SidebarOpen.open(link, from: window, newTab: false)
        expect(here && document.fileURL == real && document.read == Data("# Real\n".utf8), "a link to a file, picked in the sidebar, shows the file in the tab",
               "\(here), \(document.fileURL?.lastPathComponent ?? "none"), \(document.read.count) bytes")
    }

    static func checkTabsInSidebar() {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("hashbrown-tabs-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("page.md")
        try? Data("# A page\n\nWords.\n".utf8).write(to: file)
        defer {
            UserDefaults.hashbrown.removeObject(forKey: WindowTabs.inSidebar)
            FolderTrees.shared.forget(folder)
            try? fm.removeItem(at: SidebarRecord.file(for: folder))
            try? fm.removeItem(at: folder)
        }
        var workspace = Workspace()
        workspace.folders = [folder]
        SidebarOpen.handoff[file] = WindowTabs.Sidebar(shown: true, workspace: workspace)
        let hosting = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "# A page\n\nWords.\n")), fileURL: file))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 820, height: 640),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.contentView = nil; window.toolbar = nil; window.close() }
        func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
            guard let view else { return [] }
            return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
        }
        func settle(until done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            repeat { RunLoop.main.run(until: Date().addingTimeInterval(0.05)); window.layoutIfNeeded() } while !done() && Date() < end
            finishQueuedWork()
        }
        func list() -> NSOutlineView? { views(NSOutlineView.self, in: hosting).first { $0.window != nil && $0.visibleRect.width > 0 } }
        /// How far under the window's top the folder list starts.
        func listTop() -> CGFloat { list()?.enclosingScrollView.map { window.frame.height - $0.convert($0.bounds, to: nil).maxY } ?? -1 }
        func rows() -> Int { views(TabsHook.self, in: hosting).filter { $0.row && $0.window != nil }.count }
        settle { list() != nil && rows() == 1 }
        guard let model = views(TabsHook.self, in: hosting).first?.tabs, let page = views(HBTextView.self, in: hosting).first?.page else {
            return expect(false, "a document window opens with its tabs and its page")
        }
        let plain = listTop()
        expect(rows() == 1, "as it comes, the tabs are a row in the top bar")
        // A click on the sidebar's first rows reaches the list. (Seen on the test Mac, 2026-12-09: with the tabs
        // in the bar, the folders at the top of the sidebar answered no click, and files further down did.)
        func hit(row: Int) -> String {
            guard let list = list(), let frame = window.contentView?.superview else { return "no list" }
            let spot = list.convert(NSPoint(x: list.rect(ofRow: row).midX, y: list.rect(ofRow: row).midY), to: nil)
            var view = frame.hitTest(frame.convert(spot, from: nil)), chain: [String] = []
            while let now = view, now !== list, chain.count < 6 { chain.append(String(describing: type(of: now))); view = now.superview }
            return view === list ? "list" : chain.joined(separator: " < ") + " at \(Int(spot.x)),\(Int(window.frame.height - spot.y))"
        }
        expect(hit(row: 0) == "list", "a click on the first row of the folders reaches the list", hit(row: 0))
        // The sidebar's own divider is the one furthest left; the page's pane stands an edge in from the window's.
        if let divider = views(PaneDividerView.self, in: hosting).min(by: { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }) {
            let drawn = divider.convert(divider.bounds, to: nil).minX
            expect(abs(divider.width - drawn) < 0.5, "a drag of the sidebar's edge starts from the width the sidebar has", "from \(divider.width), drawn \(drawn)")
        }

        UserDefaults.hashbrown.set(true, forKey: WindowTabs.inSidebar)
        settle { rows() == 0 }
        model.read()
        // By the height the sidebar counts for it, when it shares out the rest (`OpenTabs.height`).
        expect(rows() == 0 && abs(listTop() - plain - OpenTabs.height(1)) < 1, "with Tabs in Sidebar on, the top bar has no row of tabs and the folders start under the list of them",
               "rows \(rows()), folders at \(listTop()), were at \(plain)")
        expect(window.isMovable, "and the bar, with no tabs in it, moves the window anywhere")
        expect(WindowTabs.sidebar(of: window).map { $0.shown && $0.workspace.folders == [folder] } == true,
               "a new tab takes the window's sidebar: open, with its folders", "\(String(describing: WindowTabs.sidebar(of: window)))")

        // In an 820-point window Markdown Beside the Page hides the sidebar (`checkNarrowPage`).
        page.toggleSource()
        settle { list() == nil && rows() == 1 }
        expect(list() == nil && rows() == 1 && model.sidebar?.get().shown == false, "with the sidebar hidden the tabs are back in the top bar", "rows \(rows())")
        page.toggleSource()

        // The sidebar is the window's, the same in every tab. A blank page that joins the window as a tab:
        let bare = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "")), fileURL: nil))
        let second = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 820, height: 640),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        second.isReleasedWhenClosed = false
        second.contentView = bare
        defer { second.contentView = nil; second.toolbar = nil; second.close() }
        settle { views(TabsHook.self, in: bare).first?.tabs.sidebar != nil }
        guard let joined = views(TabsHook.self, in: bare).first?.tabs else { return expect(false, "a second window has its tabs") }
        window.addTabbedWindow(second, ordered: .above)
        settle { joined.read(); return joined.sidebar?.get() == model.sidebar?.get() }
        expect(joined.sidebar?.get() == model.sidebar?.get() && joined.sidebar?.get().workspace.folders == [folder],
               "a tab that joins a window takes the window's sidebar, closed as it is, with its folders",
               "\(String(describing: joined.sidebar?.get())) in a group of \(window.tabGroup?.windows.count ?? 0)")
        // What one tab does to the sidebar, the others take: opened in the new tab, it's open in the first.
        var open = joined.sidebar?.get() ?? .init()
        open.shown = true
        open.width = 300
        model.sidebar?.set(open)
        settle { list() != nil && rows() == 0 }
        expect(list() != nil && rows() == 0 && model.sidebar?.get() == open, "a sidebar another tab opened is open in this tab, at its width", "rows \(rows())")
        // And hidden in this one (by the Markdown beside the page), it's hidden in the other.
        page.toggleSource()
        settle { joined.sidebar?.get().shown == false }
        expect(joined.sidebar?.get().shown == false && joined.sidebar?.get().width == 300, "hidden in one tab, the sidebar is hidden in the other")
        page.toggleSource()
        open.shown = true
        model.sidebar?.set(open)
        settle { list() != nil && rows() == 0 }
        window.tabGroup?.removeWindow(second)

        UserDefaults.hashbrown.set(false, forKey: WindowTabs.inSidebar)
        settle { rows() == 1 }
        expect(rows() == 1 && listTop() == plain, "turned off, the tabs are a row in the bar again and the folders are where they were", "folders at \(listTop())")
    }

    /// Sol's review, 4: a Mac that turned automatic update checks off before Sparkle keeps them off, unless
    /// Sparkle already keeps a choice of its own; the old setting goes.
    static func checkUpdateChoiceCarriesOver() {
        let defaults = UserDefaults.hashbrown
        defer { ["automaticUpdates", "SUEnableAutomaticChecks"].forEach(defaults.removeObject(forKey:)) }
        defaults.set(false, forKey: "automaticUpdates")
        expect(Updates.carriedOver(defaults) == false && defaults.object(forKey: "automaticUpdates") == nil,
               "automatic update checks turned off before Sparkle are handed to Sparkle off, and the old setting goes")
        defaults.set(false, forKey: "automaticUpdates")
        defaults.set(true, forKey: "SUEnableAutomaticChecks")
        expect(Updates.carriedOver(defaults) == nil && defaults.object(forKey: "automaticUpdates") == nil,
               "a choice Sparkle already keeps wins over the old one")
        expect(Updates.carriedOver(defaults) == nil, "and with no old setting there's nothing to carry over")
    }

    /// Editing a table's cell, with the keys a person uses. Return puts a break inside the cell, Tab adds a row
    /// after the last cell; a line too long for its column wraps and the row grows to hold it; a cell passed through
    /// keeps its Markdown; and a page left alone with a cell being edited lays nothing out and draws nothing.
    static func checkTableCells() {
        let source = "Before.\n\n| Name | Note |\n| --- | --- |\n| one | **bold** and [a link](https://example.com) |\n| two | plain |\n\nAfter.\n"
        let page = Page(source)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)
        // Drawing is what puts a table on the page.
        if let bitmap = page.view.bitmapImageRepForCachingDisplay(in: page.view.bounds) { page.view.cacheDisplay(in: page.view.bounds, to: bitmap) }
        guard let table = page.view.subviews.compactMap({ $0 as? TableBlockView }).first else { return expect(false, "the table is on the page to edit") }
        func cells(in view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? cells(in: $0) } }
        func cell(_ row: Int, _ column: Int) -> LinkField? { cells(in: table).first { $0.tag == row * 1000 + column } }
        /// The cell being edited and the text view its text is typed into.
        func editing() -> (cell: LinkField, editor: NSTextView)? {
            guard let editor = window.firstResponder as? NSTextView, let cell = editor.delegate as AnyObject as? LinkField else { return nil }
            return (cell, editor)
        }
        func press(_ key: Selector) { editing()?.editor.doCommand(by: key) }
        func rows(of markdown: String) -> [[String]] {
            for block in MDDocument.parse(markdown).blocks {
                if case .table(_, _, _, let rows) = block { return rows.map { $0.map { MarkdownSerializer.serializeInlines($0.inlines) } } }
            }
            return []
        }

        // Return and Shift-Return: visible breaks in this cell, each saved as <br> on one table row.
        window.makeFirstResponder(cell(1, 0))
        expect(editing()?.cell.tag == 1000 && editing()?.editor.string == "one", "a cell that takes the keyboard shows its Markdown to edit", "\(String(describing: editing()?.editor.string))")
        editing()?.editor.setSelectedRange(NSRange(location: 3, length: 0))
        press(#selector(NSResponder.insertNewline(_:)))
        finishQueuedWork()
        expect(editing()?.cell.tag == 1000 && editing()?.editor.string == "one\n", "Return stays in the cell and inserts a break", "\(String(describing: editing()?.editor.string))")
        press(#selector(NSResponder.insertLineBreak(_:)))
        finishQueuedWork()
        expect(editing()?.cell.tag == 1000 && editing()?.editor.string == "one\n\n" && page.saved.contains("| one<br><br> |"),
               "the second break is saved without splitting the table row", page.saved)

        // Tab moves through the cells, and only Tab from the last cell appends a row.
        press(#selector(NSResponder.insertTab(_:)))
        finishQueuedWork()
        expect(editing()?.cell.tag == 1001, "Tab moves to the next cell")
        window.makeFirstResponder(cell(2, 1))
        press(#selector(NSResponder.insertTab(_:)))
        finishQueuedWork()
        expect(editing()?.cell.tag == 3000 && editing()?.editor.string == "", "Tab in the last cell appends one row")
        expect(rows(of: page.saved) == [["one<br><br>", "**bold** and [a link](https://example.com)"], ["two", "plain"], ["", ""]] && page.saved.hasSuffix("\n\nAfter.\n"),
               "the new row keeps the other cells and blocks", page.saved)

        // Typing a line too long for the column: it wraps, the row grows, and the text has that room to show in.
        let oneLine = editing()?.cell.frame.height ?? 0
        // A word wider than its column: the column widens for it as it's typed (it broke across two lines until the cell was left).
        if let now = editing() { now.editor.insertText("Wednesdays", replacementRange: now.editor.selectedRange()) }
        finishQueuedWork()
        expect(editing()?.cell.frame.height == oneLine, "a word wider than its column widens the column as it's typed, and stays on one line",
               "\(editing()?.cell.frame.height ?? 0) for a line of \(oneLine)")
        if let now = editing() { now.editor.insertText("", replacementRange: NSRange(location: 0, length: (now.editor.string as NSString).length)) }
        finishQueuedWork()
        let tableBefore = table.fittingHeight
        let long = "a sentence that goes on for a good deal longer than any column of this table has room for on one line, and then goes on some more after that"
        if let now = editing() { now.editor.insertText(long, replacementRange: now.editor.selectedRange()) }
        finishQueuedWork()
        let grown = editing()?.cell.frame.height ?? 0
        expect(editing()?.cell.tag == 3000 && grown > oneLine * 1.5 && table.fittingHeight > tableBefore + oneLine * 0.5, "a line too long for its column wraps as it's typed, and the row grows",
               "the cell was \(oneLine) high and is \(grown); the table was \(tableBefore) and is \(table.fittingHeight)")
        expect((editing()?.cell.frame.maxX ?? .infinity) <= table.bounds.width + 0.5, "inside the table, not off its edge", "\(String(describing: editing()?.cell.frame)) in \(table.bounds.width)")
        expect((editing()?.editor.frame.height ?? 0) >= grown - 6, "and the text being typed has the taller cell to show in", "the editor is \(editing()?.editor.frame.height ?? 0) high in a cell of \(grown)")
        // What's typed is in the document while the caret is still in the cell. Save, Close and Revert read
        // the document: text kept in the cell until it was left was lost by a save made before leaving it.
        expect(editing()?.cell.tag == 3000 && rows(of: page.saved) == [["one<br><br>", "**bold** and [a link](https://example.com)"], ["two", "plain"], [long, ""]],
               "what's typed in a cell is in the document at once, with the caret still in the cell", page.saved)

        // Left alone with that cell being edited, the page lays the table out no more and draws its grid no more.
        func turn() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            window.displayIfNeeded()
        }
        for _ in 0..<6 { turn() }
        let (layouts, draws) = (table.layouts, table.gridDraws)
        for _ in 0..<20 { turn() }
        expect(table.layouts == layouts && table.gridDraws == draws, "a page left alone with a cell being edited lays its table out and draws its grid no further",
               "\(table.layouts - layouts) layouts and \(table.gridDraws - draws) draws in a second")

        // Leaving the cell saves what was typed. The cell with formatting, never typed in, is as written.
        window.makeFirstResponder(page.view)
        finishQueuedWork()
        expect(rows(of: page.saved) == [["one<br><br>", "**bold** and [a link](https://example.com)"], ["two", "plain"], [long, ""]], "leaving the cell saves what was typed, and only that", page.saved)

        // A cell with formatting, passed through with Tab: edited as Markdown, shown styled again, not saved again.
        let saved = page.saved
        window.makeFirstResponder(cell(1, 1))
        expect(editing()?.editor.string == "**bold** and [a link](https://example.com)", "a cell with a link and bold text is edited as its Markdown", "\(String(describing: editing()?.editor.string))")
        press(#selector(NSResponder.insertTab(_:)))
        finishQueuedWork()
        expect(editing()?.cell.tag == 2000 && cell(1, 1)?.stringValue == "bold and a link" && page.saved == saved, "and left with Tab, it's styled text again and nothing is saved",
               "now in \(editing()?.cell.tag ?? -1); the cell shows \(cell(1, 1)?.stringValue ?? "nothing")")
        // The same with the page left alone and no cell being edited.
        window.makeFirstResponder(page.view)
        finishQueuedWork()
        for _ in 0..<6 { turn() }
        let (idleLayouts, idleDraws) = (table.layouts, table.gridDraws)
        for _ in 0..<20 { turn() }
        expect(table.layouts == idleLayouts && table.gridDraws == idleDraws && page.saved == saved, "and a page left alone after an edit lays out and draws no further",
               "\(table.layouts - idleLayouts) layouts and \(table.gridDraws - idleDraws) draws in a second")

        window.makeFirstResponder(cell(2, 0))
        editing()?.editor.setSelectedRange(NSRange(location: 2, length: 0))
        press(#selector(NSResponder.moveLeft(_:)))
        expect(editing()?.cell.tag == 2000 && editing()?.editor.selectedRange().location == 1, "an arrow moves the caret inside the cell")
        press(#selector(NSResponder.cancelOperation(_:)))
        expect(window.firstResponder === page.view, "Escape leaves the cell for the page")
        window.makeFirstResponder(cell(0, 0))
        press(#selector(NSResponder.insertBacktab(_:)))
        expect(editing()?.cell.tag == 0, "Shift-Tab at the first cell stays in the table")
        window.makeFirstResponder(page.view)

        // The sentence went to the document a keystroke at a time, and is one step to undo: back to the new
        // row as Tab made it, empty.
        page.view.undoManager?.undo()
        finishQueuedWork()
        expect(rows(of: page.saved) == [["one<br><br>", "**bold** and [a link](https://example.com)"], ["two", "plain"], ["", ""]], "and a run of typing in a cell is one step to undo", page.saved)
    }

    static func checkFactSheetTableSource() {
        let firstRow = #"| 2025: 36,781 loans, \$184.02 billion | 36,781 / \$184,019,587k | Includes the State Bank of India duplicate (4 loans, $10.7 million). Without it: 36,777 / $184.01 billion. |"#
        let secondRow = #"| "Dollar volume did fall from 2021 through 2023" | $151.48B, $150.73B, \$125.40B | True on both original and revised files. |"#
        let source = ["| Year | Amount | Note |", "| :--- | ---: | --- |", firstRow, secondRow].joined(separator: "\n") + "\n"
        let page = Page(source)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)
        if let bitmap = page.view.bitmapImageRepForCachingDisplay(in: page.view.bounds) { page.view.cacheDisplay(in: page.view.bounds, to: bitmap) }
        guard let table = page.view.subviews.compactMap({ $0 as? TableBlockView }).first else { return expect(false, "the Fact Sheet table appears on the page") }
        func fields(in view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? fields(in: $0) } }
        guard let field = fields(in: table).first(where: { $0.tag == 1000 }) else { return expect(false, "the Fact Sheet cell can be edited") }
        window.makeFirstResponder(field)
        guard let editor = window.firstResponder as? NSTextView else { return expect(false, "the Fact Sheet cell has a field editor") }
        editor.insertText(" TEST\nsecond line", replacementRange: NSRange(location: (editor.string as NSString).length, length: 0))
        finishQueuedWork()
        let changed = firstRow.replacingOccurrences(of: #"\$184.02 billion |"#, with: #"\$184.02 billion TEST<br>second line |"#)
        let expected = source.replacingOccurrences(of: firstRow, with: changed)
        expectSaved(page, expected, "typing in one Fact Sheet cell keeps all other dollar spellings byte-for-byte")
        window.makeFirstResponder(page.view)
        table.insertRow(at: 1)
        finishQueuedWork()
        expectSaved(page, expected.replacingOccurrences(of: secondRow, with: "|  |  |  |\n" + secondRow),
                    "inserting a Fact Sheet row keeps every existing row byte-for-byte")
    }

    static func checkCopyMarkdown() {
        let table = [
            "| Year | Amount | Note |",
            "| :--- | ---: | --- |",
            #"| 2025 | \$184.02 billion | Includes $10.7 million. |"#,
            #"| 2023 | $151.48B, \$125.40B | Bare and escaped dollars. |"#
        ].joined(separator: "\r\n")
        let section = "## Fact Sheet\r\n\r\n" + table + "\r\n\r\n"
        let source = "# Lending\r\n\r\nIntro.\r\n\r\n" + section + "### Detail\r\n\r\nChild.\r\n\r\n## Next\r\n\r\nLater.\r\n"
        let page = Page(source)
        let blocks = page.controller.document.blocks
        guard let heading = blocks.first(where: { if case .heading(_, 2, _) = $0 { return true }; return false }),
              let tableBlock = blocks.first(where: { if case .table = $0 { return true }; return false }) else {
            return expect(false, "the Fact Sheet copy fixture has a heading and table")
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let copiedTable = page.controller.copyMarkdown(block: tableBlock.id, section: false, to: board)
        expect(copiedTable == table && board.string(forType: .string) == table,
               "Copy Table as Markdown preserves Fact Sheet dollars and CRLF bytes", copiedTable ?? "nil")
        let copiedSection = page.controller.copyMarkdown(block: heading.id, section: true, to: board)
        let expectedSection = section + "### Detail\r\n\r\nChild.\r\n\r\n"
        expect(copiedSection == expectedSection && board.string(forType: .string) == expectedSection,
               "Copy Section as Markdown ends at the next peer heading and keeps original bytes", copiedSection ?? "nil")
    }

    static func checkTableOfContents() {
        let sections = "## Notes\n\nFirst.\n\n#### *A closer look*\n\n## Notes\n\nSecond.\n"
        let source = "# Field guide\n\n" + sections
        let page = Page(source)
        page.controller.open("#notes-1")
        expect(page.controller.currentHeading == page.controller.headings.last?.id && page.saved.isEmpty,
               "a numbered fragment goes to the second Notes without editing the page")
        guard let command = SlashCommand.matching("toc").first, command.title == "Table of Contents" else {
            return expect(false, "/toc offers a table of contents")
        }
        let window = NSWindow(contentRect: page.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        window.makeFirstResponder(page.view)
        let undo = page.view.undoManager!
        undo.groupsByEvent = false
        page.view.setSelectedRange(NSRange(location: 0, length: 0))
        undo.beginUndoGrouping()
        command.run(page.controller)
        undo.endUndoGrouping()
        let list = "- [Notes](#notes)\n  - [A closer look](#a-closer-look)\n- [Notes](#notes-1)"
        expectSaved(page, "# Field guide\n\n" + list + "\n\n" + sections,
                    "contents link to repeated headings, skip a leading title and nest skipped levels")
        undo.undo()
        expectSaved(page, source, "one Undo removes only the inserted contents")
        let plain = Page("A paragraph.\n")
        command.run(plain.controller)
        expect(plain.saved.isEmpty, "a page without headings stays untouched")
    }

    static func checkHeadingNavigation() {
        let source = "# Introduction\n\nWords.\n\n## Fact Sheet\n\nAmounts.\n\n### Detail\n\nMore.\n\n## Fact Sheet\n\nAgain.\n"
        let page = Page(source)
        let headings = page.controller.headings
        guard headings.count == 4 else { return expect(false, "the outline finds four headings", "\(headings)") }
        expect(headings.map(\.title) == ["Introduction", "Fact Sheet", "Detail", "Fact Sheet"]
               && headings.map(\.level) == [1, 2, 3, 2],
               "the sidebar outline follows parsed heading order and nesting")
        expect(page.controller.headings(matching: "fact").map(\.id) == [headings[1].id, headings[3].id],
               "Go to Heading filters case-insensitively and keeps repeated titles distinct")
        let details = Palette(page: page.controller, workspace: .constant(Workspace()), start: .headings).rows.map(\.detail)
        expect(details.count == 4 && details[1] == "## · line 5" && details[3] == "## · line 13",
               "repeated headings show distinct source lines in Go to Heading, and its accessibility label", "\(details)")
        page.controller.jumpToHeading(headings[3].id)
        expect(page.controller.currentHeading == headings[3].id && page.saved.isEmpty,
               "a heading jump marks that exact heading without editing the document")
        page.controller.load(text: "# Replacement\n", filename: "check.md", url: nil)
        expect(page.controller.headings.map(\.title) == ["Replacement"] && page.controller.currentHeading == page.controller.headings.first?.id,
               "the outline refreshes when the document changes")
    }

    /// B6.6: Find's Match Case and Whole Words, and Replace while editing: through the text view, so it saves only
    /// what changed and is one undo step; never inside a table, across a sentence's hidden HTML tag, or in Read.
    static func checkFindReplace() {
        let words = "Cat and cat.\n\nThe catalog has a cat.\n"
        var page = Page(words)
        page.controller.query = "cat"
        page.controller.refreshFind()
        var counts = [page.controller.findCount]
        page.controller.findOptions.matchCase = true
        counts.append(page.controller.findCount)
        page.controller.findOptions.wholeWords = true
        counts.append(page.controller.findCount)
        page.controller.findOptions.matchCase = false
        counts.append(page.controller.findCount)
        expect(counts == [4, 3, 2, 3], "Match Case and Whole Words narrow Find (4 matches, 3 in that case, 2 whole and in case, 3 whole)", "\(counts)")

        /// In a window, so the text view has an undo manager; one group per command, as a key press makes.
        func windowed(_ text: String) -> (Page, NSWindow) {
            let page = Page(text)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = page.view
            page.view.undoManager?.groupsByEvent = false
            return (page, window)
        }
        var window: NSWindow
        (page, window) = windowed(words)
        page.controller.query = "cat"
        page.controller.refreshFind()
        page.controller.replacement = "dog"
        page.controller.replaceCurrent()
        expectSaved(page, "dog and cat.\n\nThe catalog has a cat.\n", "Replace changes the match on show and nothing else")
        expect(page.controller.findCount == 3 && page.controller.findPosition == 0, "and Find moves on to the next", "\(page.controller.findCount) at \(page.controller.findPosition)")
        page.view.undoManager?.undo()
        expectSaved(page, words, "one Undo puts it back")

        let table = "A cat.\n\n| cat | x |\n|---|---|\n| 1 | cat |\n\nOne more cat.\n"
        (page, window) = windowed(table)
        page.controller.query = "cat"
        page.controller.refreshFind()
        page.controller.replacement = "dog"
        let replaced = page.controller.replaceAll()
        expect(replaced == 2, "Replace All replaces the page's text and leaves a table's cells to the table", "\(replaced) replaced")
        expectSaved(page, "A dog.\n\n| cat | x |\n|---|---|\n| 1 | cat |\n\nOne more dog.\n", "and saves only those two, the table as written")
        page.view.undoManager?.undo()
        expectSaved(page, table, "one Undo puts every replacement back")
        window.contentView = nil

        page = Page("Press <kbd>c</kbd>at now, cat.\n")
        page.controller.query = "cat"
        page.controller.refreshFind()
        page.controller.replacement = "dog"
        expect(page.controller.findCount == 2 && page.controller.replaceAll() == 1, "a match across a sentence's hidden tag is found but not replaced")
        expectSaved(page, "Press <kbd>c</kbd>at now, dog.\n", "so the tag stays as written")

        page = Page(words)
        page.controller.setEditing(false)
        page.controller.query = "cat"
        page.controller.refreshFind()
        page.controller.replacement = "dog"
        expect(page.controller.replaceAll() == 0 && page.saved.isEmpty, "Read never replaces", page.saved)
    }

    /// B6.5: the slash list shows there are more rows below, its headings' icons make a scale, and the picked row's
    /// icon and words read on the accent, in every theme. Drawn off screen and read back as pixels.
    static func checkSlashListLooks() {
        func drawn(_ commands: [SlashCommand], selected: Int, theme: HBTheme = .paper) -> NSBitmapImageRep? {
            let list = SlashList(frame: .zero)
            list.theme = theme
            list.commands = commands
            list.selected = selected
            list.frame = NSRect(origin: .zero, size: list.listSize)
            guard let bitmap = list.bitmapImageRepForCachingDisplay(in: list.bounds) else { return nil }
            list.cacheDisplay(in: list.bounds, to: bitmap)
            return bitmap
        }
        /// Points in the bitmap's view coordinates (flipped, as the list is) whose colour isn't `background`'s.
        func ink(_ bitmap: NSBitmapImageRep, in rect: NSRect, against background: NSColor, over minimum: CGFloat = 1.5) -> [CGPoint] {
            let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
            var found: [CGPoint] = []
            for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) where y >= 0 && y < bitmap.pixelsHigh {
                for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) where x >= 0 && x < bitmap.pixelsWide {
                    if let color = bitmap.colorAt(x: x, y: y), HBTheme.contrast(color, background) > minimum { found.append(CGPoint(x: CGFloat(x) / scale, y: CGFloat(y) / scale)) }
                }
            }
            return found
        }
        let row = SlashList.rowHeight
        /// Whether the first two of these files' rows, in an `@` list of them, are the same picture.
        func sameRows(_ files: [(name: String, folder: String)]) -> Bool {
            let list = SlashList(frame: .zero)
            list.width = 340
            list.commands = files.map { SlashCommand(title: $0.name, symbol: "doc.text", keywords: [], detail: $0.folder) { _ in } }
            list.selected = nil
            list.frame = NSRect(origin: .zero, size: list.listSize)
            guard let bitmap = list.bitmapImageRepForCachingDisplay(in: list.bounds) else { return true }
            list.cacheDisplay(in: list.bounds, to: bitmap)
            let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
            let step = Int(row * scale)
            return (Int(6 * scale)..<Int(30 * scale)).allSatisfy { y in
                (Int(10 * scale)..<Int(330 * scale)).allSatisfy { bitmap.colorAt(x: $0, y: y) == bitmap.colorAt(x: $0, y: y + step) }
            }
        }
        // A name wider than its row gave a third of it to its folder, and two files of one folder that differ past
        // there read the same (the third review, 2026-12-13).
        let reports = "../Shared Project Documentation/Weekly Reports"
        expect(!sameRows([("2026-12-13 Quarterly Operations Status East - summary and archived notes.md", reports),
                          ("2026-12-13 Quarterly Operations Status West - summary and archived notes.md", reports)]),
               "two long names in one folder that differ within the row read apart in the @ list")
        let long = "2026-12-13 Quarterly Operations Status East - summary and archived notes.md"
        expect(!sameRows([(long, "Projects/North"), (long, "Projects/South")]), "and so do two files of one long name in different folders")
        expect(sameRows([(long, reports), (long, reports)]), "where two rows that say the same are the same picture")
        let all = SlashCommand.all
        let tall = SlashList(frame: .zero)
        tall.commands = all
        func wheel(_ delta: Int32) {
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)) else { return expect(false, "wheel event") }
            tall.scrollWheel(with: event)
        }
        wheel(-2000)
        expect(tall.offset == CGFloat(all.count) - 9.5, "scrolling down reaches the last command")
        tall.selected = all.count - 1
        tall.capacity = 2
        expect(tall.offset == CGFloat(all.count - 2), "resizing to two rows keeps the last choice in view")
        tall.capacity = 9.5
        expect(tall.offset == CGFloat(all.count) - 9.5, "growing again fills the list above the last row")
        tall.selected = 0
        expect(tall.offset == 0, "keyboard navigation reveals the first command")
        tall.selected = all.count - 1
        wheel(2000)
        expect(tall.offset == 0, "scrolling up returns to the top")
        expect(all.count > SlashList.maxRows && tall.listSize.height == (CGFloat(SlashList.maxRows) + 0.5) * row + 8,
               "a list with more than nine rows shows nine and a half", "\(tall.listSize.height) points for \(all.count) rows")
        if let bitmap = drawn(all, selected: 0) {
            let half = NSRect(x: 30, y: 4 + CGFloat(SlashList.maxRows) * row, width: SlashList.width - 40, height: row / 2)
            expect(ink(bitmap, in: half, against: HBTheme.paper.codeBackground).count > 10, "and the half row is drawn, so there's plainly more below")
        }
        if let bitmap = drawn(Array(all.prefix(4)), selected: 9) {
            let heights = (0..<4).map { index -> CGFloat in
                let points = ink(bitmap, in: NSRect(x: 8, y: 4 + CGFloat(index) * row, width: 26, height: row), against: HBTheme.paper.codeBackground)
                return (points.map(\.y).max() ?? 0) - (points.map(\.y).min() ?? 0)
            }
            expect(zip(heights, heights.dropFirst()).allSatisfy { $0 > $1 }, "Heading 1 to Heading 4 have icons that get smaller in order", "\(heights)")
        }
        let faint = HBTheme.all.filter { theme in
            guard let bitmap = drawn([all[4]], selected: 0, theme: theme) else { return true }
            let best = ink(bitmap, in: NSRect(x: 12, y: 6, width: 116, height: row - 4), against: theme.primary, over: 0).reduce(CGFloat(0)) { best, point in
                let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
                return max(best, bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale)).map { HBTheme.contrast($0, theme.primary) } ?? 0)
            }
            return best < 4.4  // 4.5:1 as drawn; the bitmap rounds a pair at 4.51 to just under it
        }
        expect(faint.isEmpty, "the picked row's icon and words read at 4.5:1 or better on the primary colour in every theme", "\(faint.map { "\($0.id) \(HBTheme.contrast($0.commandInk, $0.primary))" })")
    }

    /// B6.4: Go to Heading shows a long report's headings fifteen or so at a time, none cut at the bottom edge
    /// more than the list's own scrolling cuts it.
    static func checkHeadingPickerShowsMore() {
        let page = Page((1...120).map { "## Section \($0)\n\nWords.\n" }.joined(separator: "\n"))
        let picker = hosted(PaletteView(palette: Palette(page: page.controller, workspace: .constant(Workspace()), start: .headings)), dark: false)
        finishQueuedWork()
        picker.hosting.layoutSubtreeIfNeeded()
        func scrollViews(in view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }
        guard let list = scrollViews(in: picker.hosting).max(by: { $0.contentView.bounds.height < $1.contentView.bounds.height }) else {
            return expect(false, "Go to Heading lists a long report's headings in a scroll view")
        }
        let rows = list.contentView.bounds.height / PaletteView.rowHeight
        expect(rows >= 14, "Go to Heading shows at least fourteen headings of a long report at once", "\(rows) rows")
        _ = picker.window
    }

    static func checkScrolledHeadingNavigation() {
        let source = (1...80).map { "## Section \($0)\n\nWords for section \($0).\n" }.joined(separator: "\n")
        let page = PageController()
        let rendered = hosted(PageRepresentable(page: page).frame(width: 700, height: 420), dark: false)
        page.load(text: source, filename: "check.md", url: nil)
        finishQueuedWork()
        guard let text = page.textView, let scroll = text.enclosingScrollView,
              let layout = text.layoutManager, let container = text.textContainer,
              let heading = page.headings.first(where: { $0.title == "Section 40" }),
              let range = page.shown.order.first(where: { $0.id == heading.id.uuidString })?.range else {
            return expect(false, "the long outline has a heading in the app's scroll view")
        }
        layout.ensureLayout(for: container)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let target = layout.boundingRect(forGlyphRange: glyphs, in: container)
            .offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
        page.jumpToHeading(heading.id)
        page.updateCurrentHeading()
        expect(NSIntersectsRect(target, text.visibleRect) && page.currentHeading == heading.id,
               "a jumped-to heading stays current while visible in the app's scroll view",
               "target: \(target), visible: \(text.visibleRect), scroll: \(scroll.contentView.bounds)")

        func scrollViews(in view: NSView) -> [NSScrollView] {
            var found: [NSScrollView] = []
            if let scroll = view as? NSScrollView { found.append(scroll) }
            for child in view.subviews { found += scrollViews(in: child) }
            return found
        }
        let outline = hosted(SidebarOutline(page: page).frame(width: 240, height: 300), dark: false)
        finishQueuedWork()
        outline.hosting.layoutSubtreeIfNeeded()
        let list = scrollViews(in: outline.hosting).first { ($0.documentView?.bounds.height ?? 0) > 240 }
        expect(list != nil && (list!.contentView.bounds.minY > 0),
               "a sidebar outline taller than 240 points scrolls to its current heading")
        _ = outline.window

        guard let later = page.headings.first(where: { $0.title == "Section 50" }),
              let laterRange = page.shown.order.first(where: { $0.id == later.id.uuidString })?.range else {
            return expect(false, "the long outline contains a later heading")
        }
        text.scrollRangeToVisible(laterRange)
        page.updateCurrentHeading()
        expect(!NSIntersectsRect(target, text.visibleRect) && page.currentHeading != heading.id,
               "the heading mark follows scrolling after the jumped-to heading leaves view",
               "target: \(target), visible: \(text.visibleRect), current: \(String(describing: page.currentHeading))")
        expect(page.sourceText == source, "heading navigation does not edit the document")
        _ = rendered.window
    }

    static func checkTableCommandReturn() {
        let source = "| A | B |\n|---|---|\n| one | two |\n| three | four |\n"
        let page = Page(source)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)
        if let bitmap = page.view.bitmapImageRepForCachingDisplay(in: page.view.bounds) { page.view.cacheDisplay(in: page.view.bounds, to: bitmap) }
        guard let table = page.view.subviews.compactMap({ $0 as? TableBlockView }).first else { return expect(false, "the shortcut's table appears on the page") }
        func fields(in view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? fields(in: $0) } }
        guard let field = fields(in: table).first(where: { $0.tag == 1001 }) else { return expect(false, "the shortcut has a table cell") }
        window.makeFirstResponder(field)
        guard let editor = window.firstResponder as? TableFieldEditor, editor.tableField === field,
              let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, characters: "\r",
                                         charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) else {
            return expect(false, "the table shortcut has a field editor and key event")
        }
        NSApp.postEvent(key, atStart: true)
        let delivered = NSApp.nextEvent(matching: .keyDown, until: Date().addingTimeInterval(1), inMode: .default, dequeue: true)
        expect(delivered != nil, "a ⌘Return keyDown event reaches the app queue")
        if let event = delivered {
            editor.keyDown(with: event)
        }
        finishQueuedWork()
        expectSaved(page, "| A | B |\n|---|---|\n| one | two |\n|  |  |\n| three | four |\n",
                    "a ⌘Return keyDown in a cell inserts a row below it")
    }

    /// Read never changes a table (Sol, round 3: ⌘Return in a Read cell showed a row the document never got). A Read
    /// cell takes focus to be read and copied; ⌘Return, Return, Tab from the last cell and a grid paste, sent through
    /// the cell's own field editor, leave the table as it was.
    @MainActor static func checkReadTableNeverChanges() {
        let source = "| A | B |\n|---|---|\n| one | two |\n"
        func fields(in view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? fields(in: $0) } }
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil; window.close() }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        /// The table as shown and the page's text after `act` in the last cell's editor, and whether the cell kept focus.
        func afterReading(_ act: (TableFieldEditor) -> Void) -> (label: String, cells: [String], text: String, focused: Bool, copied: String?)? {
            let page = Page(source)
            page.controller.setEditing(false)
            window.contentView = page.view
            page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)
            if let bitmap = page.view.bitmapImageRepForCachingDisplay(in: page.view.bounds) { page.view.cacheDisplay(in: page.view.bounds, to: bitmap) }
            guard let table = page.view.subviews.compactMap({ $0 as? TableBlockView }).first,
                  let cell = fields(in: table).first(where: { $0.tag == 1001 }) else { return nil }
            window.makeFirstResponder(cell)
            guard let editor = window.firstResponder as? TableFieldEditor, editor.tableField === cell else { return nil }
            act(editor)
            finishQueuedWork()
            let focused = (window.firstResponder as? TableFieldEditor)?.tableField === cell
            var copied: String?
            if focused {
                editor.selectAll(nil)
                board.clearContents()
                // As Copy writes it: a field editor's only type is the old string type.
                if editor.writeSelection(to: board, types: editor.writablePasteboardTypes) { copied = board.string(forType: .string) }
            }
            return (table.accessibilityLabel() ?? "", fields(in: table).sorted { $0.tag < $1.tag }.map(\.stringValue), page.controller.sourceText, focused, copied)
        }
        let commandReturn = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
                                             context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
        let shown = "Table, 2 columns, 1 row", cells = ["A", "B", "one", "two"]
        for (name, act) in [
            ("⌘Return", { (editor: TableFieldEditor) in commandReturn.map { editor.keyDown(with: $0) } }),
            ("Return", { $0.doCommand(by: #selector(NSResponder.insertNewline(_:))) }),
            ("Tab from the last cell", { $0.doCommand(by: #selector(NSResponder.insertTab(_:))) }),
            ("a grid paste", { editor in
                board.clearContents()
                board.setString("x\ty\nz\tw", forType: .string)
                _ = editor.pasteTable(from: board)
            })
        ] as [(String, (TableFieldEditor) -> Void)] {
            let after = afterReading(act)
            expect(after?.label == shown && after?.cells == cells && after?.text == source, "\(name) in a Read cell leaves the table as it was",
                   String(describing: after))
            if name != "Tab from the last cell" {
                expect(after?.focused == true && after?.copied == "two", "and the cell keeps focus and can be copied after \(name)", String(describing: after))
            }
        }
    }

    static func checkTableControlsAndPaste() {
        func cells(_ values: [String]) -> [MDCell] { values.map { MDCell(inlines: InlineParser.parse($0)) } }
        let token = String(repeating: "A", count: 200)
        let table = TableBlockView(blockID: UUID(), align: [.left, .left], header: cells(["Key", "Value"]), rows: [cells(["one", token])], theme: .paper, zoom: 1, editable: true)
        let controlsWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        controlsWindow.contentView = table
        table.layout(width: 480)
        func fields(in view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? fields(in: $0) } }
        func buttons(in view: NSView) -> [NSButton] { view.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? buttons(in: $0) } }
        let body = fields(in: table).first { $0.tag == 1000 }
        let menu = body?.tableMenu?() ?? nil
        let titles = menu?.items.map(\.title) ?? []
        expect(titles.contains("Insert Row Above") && titles.contains("Insert Row Below") && titles.contains("Delete Row"), "a body cell offers all row actions", "\(titles)")
        let controls = buttons(in: table)
        let labels = controls.compactMap { $0.accessibilityLabel() }
        expect(labels.contains("Row 1 actions") && labels.contains("Column 1 actions") && labels.contains("Append table row") && labels.contains("Append table column"), "each row and column has labelled native controls", "\(labels)")
        let rowOne = controls.first { $0.accessibilityLabel() == "Row 1 actions" } as? TableActionButton
        let rowZero = controls.first { $0.accessibilityLabel() == "Header row actions" } as? TableActionButton
        let columnOne = controls.first { $0.accessibilityLabel() == "Column 1 actions" } as? TableActionButton
        let columnTwo = controls.first { $0.accessibilityLabel() == "Column 2 actions" } as? TableActionButton
        expect(rowOne?.drawsButton == false && columnOne?.drawsButton == false && rowOne?.isHidden == false && columnOne?.isHidden == false,
               "idle row and column actions are only visually hidden, still native controls")
        if let grid = table.subviews.compactMap({ $0 as? NSScrollView }).first?.documentView as? TableGrid {
            let accessible = grid.accessibilityChildren()?.compactMap { $0 as? NSButton } ?? []
            expect(accessible.contains { $0 === rowOne } && accessible.contains { $0 === columnOne },
                   "visually hidden row and column actions remain in the accessibility tree")
            let point = grid.convert(NSPoint(x: 50, y: grid.rowEdges[1] - 5), to: nil)
            if let event = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                                              windowNumber: controlsWindow.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) {
                grid.mouseMoved(with: event)
                expect(rowOne?.drawsButton == true && columnOne?.drawsButton == true && rowZero?.drawsButton == false && columnTwo?.drawsButton == false,
                       "hover shows only the row and column under the pointer")
                grid.mouseExited(with: event)
                expect(rowOne?.drawsButton == false && columnOne?.drawsButton == false,
                       "row and column handles fade when the pointer leaves")
            }
        }
        if let body {
            controlsWindow.makeFirstResponder(body)
            finishQueuedWork()
            expect(rowOne?.drawsButton == true && columnOne?.drawsButton == true,
                   "keyboard focus in a cell reveals its row and column actions")
            controlsWindow.makeFirstResponder(nil)
            finishQueuedWork()
        }
        if let rowOne {
            controlsWindow.makeFirstResponder(rowOne)
            finishQueuedWork()
            expect(rowOne.drawsButton && rowOne.accessibilityLabel() == "Row 1 actions",
                   "a row action remains visible with keyboard focus and its accessible name")
            controlsWindow.makeFirstResponder(nil)
        }
        expect(table.preferredWidth(column: 480, limit: 1000) <= 500 && (fields(in: table).first { $0.tag == 1001 }?.frame.height ?? 0) > 40,
               "an unbroken 200 character token wraps in a bounded table", "width \(table.preferredWidth(column: 480, limit: 1000)), row \(fields(in: table).first { $0.tag == 1001 }?.frame.height ?? 0)")
        var shape: (rows: Int, columns: Int)?
        table.onChange = { _, header, rows in shape = (rows.count, header.count) }
        expect(controls.first { $0.accessibilityLabel() == "Append table row" }?.accessibilityPerformPress() == true,
               "the append-row button reports a successful accessibility press")
        expect(shape?.rows == 2, "VoiceOver can append one row with the bottom plus", "\(String(describing: shape))")
        expect(controls.first { $0.accessibilityLabel() == "Append table column" }?.accessibilityPerformPress() == true,
               "the append-column button reports a successful accessibility press")
        expect(shape?.columns == 3, "VoiceOver can append one column with the right plus", "\(String(describing: shape))")
        let many = TableBlockView(blockID: UUID(), align: Array(repeating: .left, count: 6), header: cells(Array(repeating: "Column heading", count: 6)), rows: [], theme: .paper, zoom: 1, editable: true)
        many.layout(width: 500)
        let contentWidth = (many.subviews.first { $0 is NSScrollView } as? NSScrollView)?.documentView?.frame.width ?? 0
        // The table's own room, plus the rail for its row buttons left of it in Edit.
        expect(contentWidth >= 720 && many.bounds.width == 500 + many.leadingRail, "many columns scroll inside the table at their minimum width", "\(contentWidth) in \(many.bounds.width)")
        expect(TableBlockView.pastedRows("one,two\nthree,four", tabular: true) == [["one", "two"], ["three", "four"]],
               "a tabular pasteboard type can carry CSV rows")
        expect(TableBlockView.pastedRows("one, two\nthree", tabular: false) == nil,
               "a multi-line prose value stays one cell")
        expect(TableBlockView.pastedRows("one\ntwo", tabular: false) == nil,
               "a single multi-line pasted value stays one cell")
        expect(TableBlockView.pastedRows("Hello, world\nSee you, then", tabular: false) == nil,
               "ordinary comma prose never becomes a grid")
        expect(TableBlockView.pastedRows("one\ttwo\r\nthree\tfour", tabular: false) == [["one", "two"], ["three", "four"]],
               "CRLF TSV pastes as two rows")

        let page = Page("| A | B |\n|---|---|\n| old | KEEP |\n")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)
        if let bitmap = page.view.bitmapImageRepForCachingDisplay(in: page.view.bounds) { page.view.cacheDisplay(in: page.view.bounds, to: bitmap) }
        guard let live = page.view.subviews.compactMap({ $0 as? TableBlockView }).first,
              let start = fields(in: live).first(where: { $0.tag == 1000 }) else { return expect(false, "table paste has a first cell") }
        window.makeFirstResponder(start)
        guard let editor = window.firstResponder as? TableFieldEditor, editor.tableField === start else {
            return expect(false, "table paste has its own field editor")
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("one\ttwo\r\nthree\tfour | five", forType: .string)
        expect(editor.pasteTable(from: board), "a real TSV paste event enters the grid path")
        finishQueuedWork()
        expect(page.saved.contains("| one | two |\n| three | four \\| five |"), "TSV fills cells, expands rows and escapes pipes", page.saved)
        page.view.undoManager?.undo()
        finishQueuedWork()
        expect(page.saved == "| A | B |\n|---|---|\n| old | KEEP |\n", "a table paste is one undo step", page.saved)
        if let oneCell = page.view.subviews.compactMap({ $0 as? TableBlockView }).first.flatMap({ fields(in: $0).first { $0.tag == 1000 } }) {
            window.makeFirstResponder(oneCell)
            if let editor = window.firstResponder as? TableFieldEditor, editor.tableField === oneCell {
                let prose = "Hello, world\nSee you, then"
                board.setString(prose, forType: .string)
                expect(!editor.pasteTable(from: board), "a plain prose paste uses native cell text insertion")
                editor.insertText(prose, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
                finishQueuedWork()
                expect(page.saved.contains("| Hello, world<br>See you, then | KEEP |"), "the review's comma prose stays in one cell and preserves KEEP", page.saved)
                board.clearContents()
                board.setString("one,two\r\nthree,four", forType: NSPasteboard.PasteboardType("public.utf8-tab-separated-values-text"))
                expect(editor.pasteTable(from: board), "an explicit tabular pasteboard type enters the grid path")
                finishQueuedWork()
                expect(page.saved.contains("| one | two |\n| three | four |"), "CRLF tabular data fills two rows", page.saved)
            } else { expect(false, "a single-cell paste has an editor") }
        } else { expect(false, "a single-cell paste has a cell") }
    }

    static func checkSplitMarkers() {
        let page = Page("Alpha.\n\nBeta.\n")
        page.controller.showSource = true
        let first = page.controller.document.blocks[0].id
        let second = page.controller.document.blocks[1].id
        let text = page.saved.isEmpty ? "Alpha.\n\nBeta.\n" : page.saved
        let beta = (text as NSString).range(of: "Beta").location
        page.controller.sourceSelectionChanged(NSRange(location: beta, length: 0))
        expect(page.controller.matchingRenderedBlock == second, "the source caret marks its rendered block")
        let secondShown = page.controller.shown.order.first { $0.id == second.uuidString }
        expect(page.controller.jumpToRenderedMatch() && page.view.selectedRange().location == secondShown?.range.location,
               "the rendered marker jumps to its block")
        let shown = page.controller.shown.order.first { $0.id == first.uuidString }
        if let shown { page.view.setSelectedRange(NSRange(location: shown.range.location, length: 0)) }
        page.controller.selectionChanged()
        expect(page.controller.matchingSourceRange == NSRange(location: 0, length: 6), "the page caret marks the matching source range", "\(String(describing: page.controller.matchingSourceRange))")
        page.controller.sourceEdited("New.\n\nAlpha.\n\nBeta.\n")
        let shifted = (page.controller.sourceText as NSString).range(of: "Beta").location
        page.controller.sourceSelectionChanged(NSRange(location: shifted, length: 0))
        expect(page.controller.matchingRenderedBlock == page.controller.document.blocks.last?.id, "the marker follows a source edit before its block")
        page.controller.sourceEdited("Alpha.\n\nBeta.\n")
        page.controller.sourceSelectionChanged(NSRange(location: beta, length: 0))
        expect(page.controller.matchingRenderedBlock == page.controller.document.blocks.last?.id, "the marker follows text restored by undo")
        let source = SourceTextView()
        source.string = "Alpha.\n\nBeta.\n"
        source.counterpartRange = NSRange(location: beta, length: 5)
        expect(source.jumpToCounterpart() && source.selectedRange().location == beta, "the source marker jumps to its block")
        page.controller.sourceEdited("First", from: source)
        page.controller.sourceEdited("Second", from: source)
        expect(page.saved == "Second" && page.view.string.contains("Alpha"), "the file gets each key before the page redraws")
        page.controller.toggleSource()
        expect(page.view.string.contains("Second"), "closing the pane renders the last source edit")
        page.controller.toggleSource()
        page.controller.sourceEdited("Earlier page", from: source)
        page.controller.load(text: "Another page", filename: "another.md", url: nil)
        page.controller.finishSourceEdit()
        expect(page.view.string.contains("Another page"), "pending source work cannot replace a new file")
    }

    static func checkMermaidSourceTyping() {
        let diagram = MermaidBlockView(blockID: UUID(), source: "flowchart TD\nA --> B", theme: .paper, zoom: 1, editable: true)
        diagram.canEdit = { true }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = diagram
        expect(diagram.openEditor(), "the Mermaid source opens for editing")
        guard let editor = diagram.subviews.compactMap({ $0 as? NSTextView }).first else { return expect(false, "the Mermaid source has a text view") }
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.insertText("\nB ", replacementRange: editor.selectedRange())
        editor.insertText("-", replacementRange: editor.selectedRange())
        editor.insertText("-", replacementRange: editor.selectedRange())
        editor.insertText("> C", replacementRange: editor.selectedRange())
        expect(editor.string.hasSuffix("B --> C") && !editor.isAutomaticDashSubstitutionEnabled,
               "typing a Mermaid arrow keeps both dashes", editor.string)
    }

    /// A callout's body, typed in and saved without leaving it: the document has the text at once, as with
    /// a table's cell, and the callout shows it styled once the body is left.
    static func checkCalloutTyping() {
        let page = Page("Before.\n\n> [!NOTE]\n> Mind the gap.\n\nAfter.\n")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)
        func draw() {
            if let bitmap = page.view.bitmapImageRepForCachingDisplay(in: page.view.bounds) { page.view.cacheDisplay(in: page.view.bounds, to: bitmap) }
        }
        func fields(in view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? fields(in: $0) } }
        func body() -> LinkField? { page.view.subviews.compactMap { $0 as? CalloutBlockView }.first.flatMap { fields(in: $0).first { $0.isEditable } } }
        draw()
        guard let field = body() else { return expect(false, "the callout's body is on the page to type in") }
        window.makeFirstResponder(field)
        guard let editor = window.firstResponder as? NSTextView else { return expect(false, "the callout's body takes the keyboard") }
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.insertText(" Then", replacementRange: editor.selectedRange())
        editor.insertText(" **look**.", replacementRange: editor.selectedRange())
        expect(window.firstResponder === editor && page.saved == "Before.\n\n> [!NOTE]\n> Mind the gap. Then **look**.\n\nAfter.\n",
               "what's typed in a callout is in the document at once, with the caret still in it", page.saved)
        window.makeFirstResponder(page.view)
        finishQueuedWork()
        draw()
        let shown = page.view.subviews.compactMap { $0 as? CalloutBlockView }.first.map { fields(in: $0).map(\.stringValue) } ?? []
        expect(page.saved == "Before.\n\n> [!NOTE]\n> Mind the gap. Then **look**.\n\nAfter.\n" && shown.contains("Mind the gap. Then look."),
               "and left, the callout shows it styled, with the file as it was typed", "\(shown)\n\(page.saved)")
        page.view.undoManager?.undo()
        finishQueuedWork()
        expect(page.saved == "Before.\n\n> [!NOTE]\n> Mind the gap.\n\nAfter.\n", "and the typing is one step to undo", page.saved)
        for command in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.cancelOperation(_:))] {
            draw()
            guard let field = body(), window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else {
                return expect(false, "the callout can be edited again")
            }
            editor.doCommand(by: command)
            finishQueuedWork()
            expect(window.firstResponder === page.view && page.controller.caretOnEmptyLine,
                   "Return and Escape move the caret below the callout")
        }
        page.type("/")
        expect(page.controller.slashList?.isHidden == false && page.saved == "Before.\n\n> [!NOTE]\n> Mind the gap.\n\n/\n\nAfter.\n",
               "the next slash opens outside the callout, before the following text", page.saved)
    }

    /// An HTML block's and a diagram's source, typed in and saved without Apply: as with a cell, the window says
    /// Edited at the first keystroke and the file on disk has the text. Cancel still takes it out again.
    static func checkSourceEditorsSave() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hashbrown-source-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("page.md")
        let markdown = "Intro.\n\n<p align=\"center\">Centered</p>\n\n```mermaid\nflowchart TD\nA --> B\n```\n\nBody.\n"
        let page = Page(markdown)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        // Wired as a window's document is (DocumentView): the page hands its text to the contents Save writes.
        let contents = DocumentContents(text: markdown, pristine: Data(markdown.utf8))
        page.controller.onCommit = { [unowned page] in
            page.saved = $0
            contents.edited($0)
        }
        let document = ContentsDocument(contents)
        document.addWindowController(NSWindowController(window: window))
        NSDocumentController.shared.addDocument(document)
        defer { NSDocumentController.shared.removeDocument(document) }
        window.makeFirstResponder(page.view)
        page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)
        if let bitmap = page.view.bitmapImageRepForCachingDisplay(in: page.view.bounds) { page.view.cacheDisplay(in: page.view.bounds, to: bitmap) }
        let undo = page.view.undoManager
        // ⌘S: the document goes to the file and the window is no longer edited. What's on disk is read back.
        func save() -> String {
            do {
                try document.writeSafely(to: file, ofType: "net.daringfireball.markdown", for: .saveOperation)
                document.updateChangeCount(.changeCleared)
                return try String(contentsOf: file, encoding: .utf8)
            } catch { return "(not saved: \(error))" }
        }
        func widget<T>(_ type: T.Type) -> T? { page.controller.widgets.liveViews.compactMap { $0 as? T }.first }

        guard let html = widget(HTMLBlockView.self), html.openEditor() else { return expect(false, "the HTML block's source opens") }
        expect(!document.isDocumentEdited, "opening the HTML source changes nothing")
        html.editor.insertText("Middle", replacementRange: (html.editor.string as NSString).range(of: "Centered"))
        finishQueuedWork()
        expect(document.isDocumentEdited && html.editing && window.firstResponder === html.editor,
               "typing in the HTML source marks the window edited, with the source still open", "edited \(document.isDocumentEdited), open \(html.editing)")
        let typedHTML = markdown.replacingOccurrences(of: "Centered", with: "Middle")
        let savedHTML = save()
        expect(savedHTML == typedHTML, "and ⌘S without Apply saves it to the file", savedHTML)
        html.cancel()
        expect(page.saved == markdown && document.isDocumentEdited && undo?.canUndo == false,
               "Cancel takes it out of the document, leaves nothing to undo, and the window edited", "\(page.saved)\nedited \(document.isDocumentEdited), undo \(undo?.undoActionName ?? "-")")
        let cancelledHTML = save()
        expect(cancelledHTML == markdown, "so the next save puts the file back as it was", cancelledHTML)

        guard let diagram = widget(MermaidBlockView.self), diagram.openEditor(), let editor = window.firstResponder as? NSTextView else {
            return expect(false, "the diagram's source opens and takes the keyboard")
        }
        expect(!document.isDocumentEdited, "opening the diagram's source changes nothing")
        editor.insertText("C", replacementRange: (editor.string as NSString).range(of: "B"))
        finishQueuedWork()
        expect(document.isDocumentEdited && window.firstResponder === editor, "typing in the diagram's source marks the window edited, with the source still open")
        let typedDiagram = markdown.replacingOccurrences(of: "A --> B", with: "A --> C")
        let savedDiagram = save()
        expect(savedDiagram == typedDiagram, "and ⌘S without Apply saves it to the file", savedDiagram)
        _ = diagram.textView(editor, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        let cancelledDiagram = save()
        expect(page.saved == markdown && cancelledDiagram == markdown && undo?.canUndo == false,
               "Cancel takes it out of the document and the file again, and leaves nothing to undo", "\(cancelledDiagram)\nundo \(undo?.undoActionName ?? "-")")

        // Typed, then applied with ⌘↩: the file as before, and still one step to undo.
        diagram.openEditor()
        editor.insertText("C", replacementRange: (editor.string as NSString).range(of: "B"))
        finishQueuedWork()
        if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
                                      context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
            diagram.keyDown(with: key)
        }
        finishQueuedWork()
        expect(page.saved == typedDiagram && widget(MermaidBlockView.self) !== diagram, "⌘↩ applies what's typed and draws the diagram again", page.saved)
        undo?.undo()
        finishQueuedWork()
        expect(page.saved == markdown, "and one Undo takes the whole edit back", page.saved)
    }

    static func checkEditorReview() {
        let app = AppState.shared
        let saved = app.typography
        defer { app.typography = saved }
        var style = Typography()
        style.text = "Papyrus"
        app.typography = style
        for trait in [NSFontTraitMask.boldFontMask, .italicFontMask] {
            let marker = trait == .boldFontMask ? "**" : "*"
            let p = Page("hello world\n")
            p.view.setSelectedRange(NSRange(location: 0, length: 5))
            p.controller.toggleTrait(trait)
            expectSaved(p, "\(marker)hello\(marker) world\n", "emphasis with a missing font face")
            p.controller.toggleTrait(trait)
            expectSaved(p, "hello world\n", "remove emphasis after fallback")
            p.view.setSelectedRange(NSRange(location: 6, length: 0))
            p.controller.toggleTrait(trait)
            p.type("big")
            expectSaved(p, "hello \(marker)big\(marker)world\n", "typing emphasis with a missing font face")
        }
        style.text = "Georgia"
        style.headings[0].family = "Helvetica"
        style.headings[0].ink = .link
        style.mono = "Menlo"
        style.lineNumbers = .absolute
        app.typography = style
        let p = Page("# Toptext *more* [link](abc)\n")
        p.pressReturn(after: "Top")
        let storage = p.view.textStorage!
        func color(_ word: String) -> NSColor? {
            storage.attribute(.foregroundColor, at: (storage.string as NSString).range(of: word).location, effectiveRange: nil) as? NSColor
        }
        expect(color("text") == p.controller.theme.ink && color("link") == p.controller.theme.link, "split heading resets ink and keeps links")
        expectSaved(p, "# Top\n\ntext *more* [link](abc)\n", "split heading preserves inline emphasis")
        let context = HTMLContext(baseURL: nil, theme: p.controller.theme, zoom: 1)
        let html = HTMLTextPiece([HTMLRun(text: "a"), HTMLRun(text: "b", code: true)], align: nil, heading: 0, bold: false, context: context).field.attributedStringValue
        let heading = HTMLTextPiece([HTMLRun(text: "h")], align: nil, heading: 1, bold: false, context: context).field.attributedStringValue
        expect((html.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.familyName == "Georgia"
            && (html.attribute(.font, at: 1, effectiveRange: nil) as? NSFont)?.familyName == "Menlo"
            && (heading.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.familyName == "Helvetica"
            && heading.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == context.theme.link, "HTML uses page, code and heading settings")
        let lines = Page("# Top\r\n\r\n| A | B |\r\n|---|---|\r\n| a | b |\r\n\r\n```swift\r\none\r\ntwo\r\n```\r\n\r\n# Next\r\n")
        func line(_ word: String) -> Int { lines.controller.lineNumber(at: (lines.view.string as NSString).range(of: word).location) }
        expect(line("one") == 8 && line("two") == 9 && line("Next") == 12, "source numbers include blank lines, tables and code fences")
        lines.type("!", after: "Top")
        expect(line("Next") == 12, "typing keeps source line numbers")
        let quoted = Page("> alpha\n>\n> bravo\n>\n> ```\n> echo\n> ```\n>\n> > end\n\n# Next\n")
        expect(quoted.controller.sourceLines == [1, 3, 6, 9, 11], "quoted paragraphs, fences and nested quotes follow source lines", "\(quoted.controller.sourceLines)")
        quoted.type("!", after: "alpha")
        expect(quoted.controller.sourceLines == [1, 3, 6, 9, 11], "editing a quote keeps its file numbers", "\(quoted.controller.sourceLines)")
        let blank = Page("# Top\n\nalpha\n\nbravo\n")
        blank.pressReturn(after: "bravo")
        expect(blank.controller.sourceLines == [1, 3, 5, 6], "Return at the end continues the file count", "\(blank.controller.sourceLines)")
        blank.pressReturn(after: "alpha")
        expect(blank.controller.sourceLines == [1, 3, 4, 5, 6], "a blank row leaves the next block its number", "\(blank.controller.sourceLines)")
        let code = Page("Press <kbd>key</kbd> and <code>value</code>\n\n```\ncommand\n```\n")
        for word in ["key", "value", "command"] {
            let range = (code.view.string as NSString).range(of: word)
            code.view.setSelectedRange(range)
            for trait in [NSFontTraitMask.boldFontMask, .italicFontMask] {
                code.controller.toggleTrait(trait)
                let font = code.view.textStorage!.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
                expect(font?.familyName == "Menlo", "formatting keeps the code font on \(word)")
                code.controller.toggleTrait(trait)
            }
        }
        for name in ["demo.swift", "demo.yaml", "demo.txt"] {
            lines.controller.load(text: "a\nb\nc\n", filename: name, url: nil)
            lines.controller.setEditing(true)
            expect(line("c") == 3 && lines.view.numberGutter > 0, "numbers in \(name)")
        }
        do {
            _ = try SlashCommand.bookmark("not a URL")
            expect(false, "reject malformed web address")
        } catch { expect(error.localizedDescription.contains("https://"), "invalid address gives a useful example") }
        expect((try? SlashCommand.bookmark("https://%3Ctag%3E.com")) == nil, "a pasted host cannot add HTML to a link label")
        style = Typography()
        style.indentSections = true
        style.indentWidth = 8
        app.typography = style
        let quote = Page("#### Title\n\n> Quote text\n")
        let bar = quote.view.quoteBars(in: NSRange(location: 0, length: quote.view.textStorage!.length)).first
        let indent = quote.view.layoutManager!.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minX
        expect(bar?.minX == quote.view.textContainerOrigin.x + indent && indent > 0, "quote bar follows section inset")
        app.typography.indentWidth = 3
        let long = String(repeating: "Some words that fill a line and wrap. ", count: 8)
        let q = Page("# Top\n\nFirst " + long + "\n\n## Middle\n\nBody " + long + "\n\n# End\n\n" + long + "\n")
        let v = q.view
        v.isVerticallyResizable = true
        v.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        scroll.documentView = v
        let layout = v.layoutManager!, column = v.textContainer!
        func position(_ word: String) -> Int { (v.string as NSString).range(of: word).location }
        func matches() -> Bool {
            layout.ensureLayout(for: column)
            let section = position("Middle")..<position("End")
            var correct = true
            layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: column)) { rect, _, _, glyphs, _ in
                if (rect.minX > 0.5) != section.contains(layout.characterIndexForGlyph(at: glyphs.location)) { correct = false }
            }
            return correct
        }
        expect(matches(), "section starts at heading")
        let at = NSRange(location: position("Middle") - 1, length: 0)
        v.setSelectedRange(at)
        v.insertText(String(String(repeating: "Pasted words that run over several lines of the page. ", count: 10).prefix(530)), replacementRange: at)
        expect(matches(), "wrapping before a heading after paste uses the updated section boundary")
        v.insertText("", replacementRange: NSRange(location: at.location, length: 250))
        expect(matches(), "cutting text above a heading keeps sections aligned")
    }

    static func checkTypography() {
        let app = AppState.shared
        let old = app.typography
        defer { app.typography = old }
        var style = Typography()
        style.size = 19
        style.text = "Georgia"
        style.mono = "Menlo"
        style.spacing = 8
        style.colorHeadings = true
        style.headings[1].family = "Helvetica"
        style.headings[1].ink = .link
        style.readingWidth = 540
        style.editingWidth = 440
        style.leftAligned = true
        style.indentSections = true
        style.lineNumbers = .relative
        style.covers = .scroll
        app.typography = style
        expect(Typography.load(from: .hashbrown) == style, "typography choices survive a reload")
        let source = "# Top\n\n## Part\n\nText **bold** and *italic* with " + "\u{60}code\u{60} here.\n\n# Next\n"
        let page = Page(source)
        let storage = page.view.textStorage!
        func at(_ needle: String) -> Int { (page.view.string as NSString).range(of: needle).location }
        func font(_ needle: String) -> NSFont { storage.attribute(.font, at: at(needle), effectiveRange: nil) as! NSFont }
        func inset(_ needle: String) -> CGFloat {
            let layout = page.view.layoutManager!
            return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: at(needle)), effectiveRange: nil).minX
        }
        let zoom = page.controller.zoom
        expect(font("Text").familyName == "Georgia" && abs(font("Text").pointSize - 19 * zoom) < 0.01 && font("code").familyName == "Menlo",
               "body and code fonts are independent", "\(font("Text")) \(font("code"))")
        expect(font("Part").familyName == "Helvetica" && storage.attribute(.foregroundColor, at: at("Part"), effectiveRange: nil) as? NSColor == page.controller.theme.link, "a heading can override its theme color and font")
        expect((storage.attribute(.paragraphStyle, at: at("Text"), effectiveRange: nil) as? NSParagraphStyle)?.lineSpacing == 8, "page spacing follows the setting")
        expect(inset("Part") > inset("Top") && inset("Text") == inset("Part") && inset("Next") == inset("Top"),
               "a heading indents its section until the next peer or parent", "\(inset("Top")) \(inset("Part")) \(inset("Text")) \(inset("Next"))")
        expect(page.view.measure == 440 * zoom && page.view.textContainerOrigin.x == 64 && page.controller.lineNumber(at: at("Next")) == 7, "Edit has its own width and file line numbers")
        page.type("!", after: "here.")
        expectSaved(page, source.replacingOccurrences(of: "here.", with: "here.!"), "custom fonts preserve Markdown emphasis and the original headings")
        page.controller.setEditing(false)
        expect(page.view.measure == 540 * zoom && page.view.numberGutter == 0, "Read has its own width and no editor numbers")
        let file = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("notes.md")
        let note = "---\ncover: Resources/AppIcon.png\n---\n\nHello\n"
        page.controller.load(text: note, filename: "notes.md", url: file)
        expect(page.controller.cover != nil && page.view.textContainerInset.height > 144, "local front matter cover scrolls with the page")
        app.typography.covers = .pinned
        page.controller.rebuild(keepUndo: true)
        expect(page.controller.cover != nil && page.view.textContainerInset.height == 36, "a pinned cover leaves the text inset alone")
        app.typography.covers = .hidden
        page.controller.rebuild(keepUndo: true)
        expect(page.controller.cover == nil && page.controller.sourceText == note, "hiding a cover keeps its source")
    }

    static func checkSettings() {
        for tab in SettingsTab.allCases {
            for dark in [false, true] {
                guard let bitmap = settingsPicture(tab, dark: dark) else {
                    expect(false, "the \(tab.rawValue) tab of Settings can be drawn")
                    continue
                }
                let width = bitmap.pixelsWide, height = bitmap.pixelsHigh
                let scale = CGFloat(width) / SettingsView.size.width
                let margin = Int(10 * scale)
                func ink(_ x: Int, _ y: Int, against paper: NSColor) -> Bool {
                    guard let here = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), let paper = paper.usingColorSpace(.deviceRGB) else { return false }
                    return abs(here.redComponent - paper.redComponent) + abs(here.greenComponent - paper.greenComponent) + abs(here.blueComponent - paper.blueComponent) > 0.12
                }
                let paper = bitmap.colorAt(x: 2, y: 2) ?? .clear
                var edges: [String] = []
                for (edge, xs, ys) in [("left", 0..<margin, 0..<height), ("right", (width - margin)..<width, 0..<height), ("bottom", 0..<width, (height - margin)..<height)] {
                    if xs.contains(where: { x in stride(from: ys.lowerBound, to: ys.upperBound, by: 2).contains { ink(x, $0, against: paper) } }) { edges.append(edge) }
                }
                expect(edges.isEmpty, "Settings, \(tab.rawValue), \(dark ? "dark" : "light"): nothing is cut off at the window's edges", "drawn against the \(edges.joined(separator: " and ")) edge")
            }
        }
    }

    /// Word count and document statistics: gating while hidden, coalescing across rapid selections, page counts
    /// from `MDDocument`, selection counts from `HBTextView` leaving out hidden inline HTML tags (`HBKey.tag`),
    /// tag-added characters (`HBKey.shownForTag`), list markers and footnotes while counting tables, callouts,
    /// diagrams and HTML blocks from the document, live edits, non-Markdown files, source/table selections,
    /// palette commands, reload-pill coexistence, and VoiceOver accessibility of the popover.
    static func checkWordCount() {
        let savedShow = AppState.shared.showWordCount
        let savedDelay = PageController.selectionStatsDelay
        defer {
            AppState.shared.showWordCount = savedShow
            PageController.selectionStatsDelay = savedDelay
        }
        AppState.shared.showWordCount = false

        // A cold count must follow the current page and selection, even if the file changes before it finishes.
        let large = Page(String(repeating: "one two three\n\n", count: 5000))
        let replaced = Page(String(repeating: "old text ", count: 8000))
        AppState.shared.showWordCount = true
        expect(large.controller.statsDirty && replaced.controller.statsDirty, "large pages defer the first pill count")
        large.view.selectAll(nil)
        replaced.controller.load(text: "New page", filename: "new.md", url: nil)
        let deadline = Date().addingTimeInterval(5)
        while large.controller.statsDirty && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        expect(large.controller.stats.words == 15000 && large.controller.selectionStats == large.controller.stats,
               "the first count picks up Select All while counting")
        let middle = NSRange(location: 4, length: large.view.textStorage!.length - 11)
        large.view.setSelectedRange(middle)
        large.controller.refreshStatsNow()
        expect(large.controller.selectionStats?.words == 14998, "a long selection counts both partial paragraphs and the blocks between")
        expect(replaced.controller.stats.words == 2 && replaced.controller.pageCountRuns == 1,
               "a cancelled count cannot overwrite the replacement page")
        AppState.shared.showWordCount = false

        let markdown = """
        # Title

        Press <kbd>Save</kbd> for un<b>be</b>lievable line<br>break and ![](cat.png) here[^1].

        [^1]: Footnote body.

        1. first
        2. second
           - [x] nested

        | A | B |
        |---|---|
        | One | Two |

        > [!NOTE] Heads up
        > Watch out

        Between.

        > Intro
        >
        > | Q | R |
        > |---|---|
        > | x | y |

        ```mermaid
        flowchart LR
          A[Start] --> B[End]
        ```

        <details><summary>More</summary>

        Inside text.
        </details>

        ---

        ![alt](missing.png)

        """
        let page = Page(markdown)
        let controller = page.controller
        let storage = page.view.textStorage!
        let ns = storage.string as NSString
        let expectedPage = DocumentStats.count(document: controller.document)

        func waitForSelectionStats() {
            RunLoop.main.run(until: Date().addingTimeInterval(PageController.selectionStatsDelay + 0.04))
            finishQueuedWork()
        }

        // Gating check (behavior, not timing): nothing counts at load or on selection while both pill and popover are hidden.
        expect(controller.pageCountRuns == 0 && controller.selectionCountRuns == 0,
               "no page or selection count runs at load while pill and popover are hidden",
               "pageRuns \(controller.pageCountRuns), selRuns \(controller.selectionCountRuns)")
        page.view.setSelectedRange(NSRange(location: 0, length: storage.length))
        page.view.setSelectedRange(NSRange(location: 0, length: 5))
        controller.toggleSource()
        controller.sourceSelectionChanged(NSRange(location: 0, length: 5))
        controller.toggleSource()
        waitForSelectionStats()
        expect(controller.pageCountRuns == 0 && controller.selectionCountRuns == 0 && controller.selectionStats == nil,
               "selections run zero counts while pill and popover stay hidden",
               "pageRuns \(controller.pageCountRuns), selRuns \(controller.selectionCountRuns), sel \(String(describing: controller.selectionStats))")

        // Opening the popover counts page and active selection once right away.
        controller.showStats = true
        expect(controller.pageCountRuns == 1 && controller.selectionCountRuns == 1
               && controller.stats == expectedPage
               && controller.selectionStats == DocumentStats(words: 1, characters: 5, charactersWithoutSpaces: 5),
               "opening Document Statistics counts page and current selection once",
               "pageRuns \(controller.pageCountRuns), selRuns \(controller.selectionCountRuns), sel \(String(describing: controller.selectionStats))")

        // Closing the popover gates selection counting again until the pill or popover opens.
        controller.showStats = false
        page.view.setSelectedRange(NSRange(location: 0, length: storage.length))
        waitForSelectionStats()
        expect(controller.selectionCountRuns == 1,
               "closing the popover stops selection counting while the pill is hidden",
               "selRuns \(controller.selectionCountRuns)")

        // Turning on the floating pill counts once right away and Select All matches the whole page.
        AppState.shared.showWordCount = true
        expect(controller.selectionCountRuns == 2 && controller.selectionStats == controller.stats,
               "showing the word-count pill counts immediately and Select All matches whole-page statistics",
               "selRuns \(controller.selectionCountRuns), selection: \(String(describing: controller.selectionStats)), page: \(controller.stats)")

        // Coalescing check: five rapid drag/Shift-arrow selection steps run zero synchronous counts and coalesce into one recount.
        let runsBeforeDrag = controller.selectionCountRuns
        for length in 1...5 {
            page.view.setSelectedRange(NSRange(location: 0, length: length))
        }
        expect(controller.selectionCountRuns == runsBeforeDrag,
               "rapid selection changes do not recount synchronously on each event",
               "selRuns \(controller.selectionCountRuns) vs \(runsBeforeDrag)")
        waitForSelectionStats()
        expect(controller.selectionCountRuns == runsBeforeDrag + 1
               && controller.selectionStats == DocumentStats(words: 1, characters: 5, charactersWithoutSpaces: 5),
               "rapid selection changes coalesce into one recount of the final range",
               "selRuns \(controller.selectionCountRuns) vs \(runsBeforeDrag + 1), sel \(String(describing: controller.selectionStats))")

        // Clearing selection returns selectionStats to nil immediately without recounting.
        page.view.setSelectedRange(NSRange(location: 0, length: 0))
        expect(controller.selectionStats == nil && controller.selectionCountRuns == runsBeforeDrag + 1,
               "clearing the selection clears selection stats immediately without recounting")

        // Zero delay for the remaining selection-accuracy checks so they finish on the next turn.
        PageController.selectionStatsDelay = 0
        func select(_ range: NSRange) {
            page.view.setSelectedRange(range)
            finishQueuedWork()
        }

        // Inline HTML tags: selecting across `<kbd>Save</kbd>`, including starting and ending mid-tag, counts only "Save".
        let kbdOpen = ns.range(of: "<kbd>")
        let kbdClose = ns.range(of: "</kbd>")
        let midTagRange = NSRange(location: kbdOpen.location + 2, length: kbdClose.location + 2 - (kbdOpen.location + 2))
        select(midTagRange)
        expect(controller.selectionStats == DocumentStats(words: 1, characters: 4, charactersWithoutSpaces: 4),
               "selecting across hidden inline HTML tags (even mid-tag) leaves tag characters out",
               "\(String(describing: controller.selectionStats))")

        // Mid-word tags (`un<b>be</b>lievable`) stay one word without counting `<b>` or `</b>`.
        let unRange = ns.range(of: "un")
        let lievableRange = ns.range(of: "lievable")
        select(NSRange(location: unRange.location, length: NSMaxRange(lievableRange) - unRange.location))
        expect(controller.selectionStats == DocumentStats(words: 1, characters: 12, charactersWithoutSpaces: 12),
               "selecting across mid-word inline tags keeps them as one word",
               "\(String(describing: controller.selectionStats))")

        // `<br>` adds `HBKey.tag` ("<br>") and `HBKey.shownForTag` ("\n"): both stay out of chars while keeping 2 words.
        let lineRange = ns.range(of: "line")
        let breakRange = ns.range(of: "break")
        select(NSRange(location: lineRange.location, length: NSMaxRange(breakRange) - lineRange.location))
        expect(controller.selectionStats == DocumentStats(words: 2, characters: 9, charactersWithoutSpaces: 9),
               "selecting across <br> omits tag and shownForTag while keeping two words",
               "\(String(describing: controller.selectionStats))")

        // Selecting across a numbered + nested task list omits list markers (`1.`, `2.`, checkbox).
        let firstItem = ns.range(of: "1.  first")
        let nestedItem = ns.range(of: "nested")
        select(NSRange(location: firstItem.location, length: NSMaxRange(nestedItem) - firstItem.location))
        expect(controller.selectionStats == DocumentStats(words: 3, characters: 17, charactersWithoutSpaces: 17),
               "selecting across lists omits bullets, numbers and task boxes",
               "\(String(describing: controller.selectionStats))")

        // Widget attachments: find each widget in storage and verify its individual selection stats.
        var widgetLocations: [(kind: String, index: Int)] = []
        for idx in 0..<storage.length where (storage.attribute(HBKey.kind, at: idx, effectiveRange: nil) as? String) == "widget" {
            if let id = storage.attribute(HBKey.block, at: idx, effectiveRange: nil) as? String {
                let part = storage.attribute(HBKey.part, at: idx, effectiveRange: nil) as? [Int]
                let tag = part == nil ? id : "\(id)#\(part!)"
                widgetLocations.append((tag, idx))
            }
        }
        // Order in fixture: table (0), callout (1), quoted table (2), mermaid (3), details html (4), rule (5), image (6).
        expect(widgetLocations.count == 7, "all seven widget attachments are present in storage", "\(widgetLocations.count)")
        if widgetLocations.count == 7 {
            select(NSRange(location: widgetLocations[0].index, length: 1))
            expect(controller.selectionStats == DocumentStats(words: 4, characters: 8, charactersWithoutSpaces: 8),
                   "selecting a table widget counts its cells from MDDocument", "\(String(describing: controller.selectionStats))")

            select(NSRange(location: widgetLocations[1].index, length: 1))
            expect(controller.selectionStats == DocumentStats(words: 4, characters: 17, charactersWithoutSpaces: 15),
                   "selecting a callout widget counts its title and body from MDDocument", "\(String(describing: controller.selectionStats))")

            select(NSRange(location: widgetLocations[2].index, length: 1))
            expect(controller.selectionStats == DocumentStats(words: 4, characters: 4, charactersWithoutSpaces: 4),
                   "selecting a table inside a quote counts only that table, not the outer quote", "\(String(describing: controller.selectionStats))")

            select(NSRange(location: widgetLocations[3].index, length: 1))
            expect(controller.selectionStats == DocumentStats(words: 2, characters: 8, charactersWithoutSpaces: 8),
                   "selecting a Mermaid widget counts its drawn labels from MDDocument", "\(String(describing: controller.selectionStats))")

            select(NSRange(location: widgetLocations[4].index, length: 1))
            expect(controller.selectionStats == DocumentStats(words: 3, characters: 16, charactersWithoutSpaces: 15),
                   "selecting an HTML block widget counts its visible flow text", "\(String(describing: controller.selectionStats))")
        }

        select(NSRange(location: 0, length: 0))

        // Live edits update stats immediately: typing in prose, table cell, callout and diagram source.
        // Put the page in a window first so UndoManager is active for cancelSource and table cell editing.
        let window = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 800, height: 1200), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        let wordsBefore = controller.stats.words
        page.type(" extra", after: "Title")
        expect(controller.stats.words == wordsBefore + 1, "typing on the page updates word count live", "\(controller.stats.words) vs \(wordsBefore + 1)")

        if case .table(let tableID, let align, let header, var rows)? = controller.document.blocks.first(where: { if case .table = $0 { return true }; return false }) {
            rows[0][0] = MDCell(inlines: [.text("One added")])
            controller.typed(.table(id: tableID, align: align, header: header, rows: rows), name: "Edit Table", startsRun: true)
            expect(controller.stats.words == wordsBefore + 2, "typing in a table cell updates word count live", "\(controller.stats.words)")
        }
        if case .code(let mermaidID, "mermaid", let original)? = controller.document.blocks.first(where: { if case .code(_, "mermaid", _) = $0 { return true }; return false }) {
            controller.typedSource(.code(id: mermaidID, language: "mermaid", text: "flowchart LR\n  A[Start now] --> B[End]"), name: "Edit Diagram")
            expect(controller.stats.words == wordsBefore + 3, "typing in a diagram editor updates word count live", "\(controller.stats.words)")
            controller.cancelSource(.code(id: mermaidID, language: "mermaid", text: original))
            expect(controller.stats.words == wordsBefore + 2, "cancelling a diagram edit reverts word count", "\(controller.stats.words)")
        }

        // Source pane selection counts selected Markdown.
        controller.toggleSource()
        let sourceNS = controller.sourceText as NSString
        let sourceTitle = sourceNS.range(of: "# Title extra")
        controller.sourceSelectionChanged(sourceTitle)
        finishQueuedWork()
        expect(controller.selectionStats == DocumentStats(words: 2, characters: 11, charactersWithoutSpaces: 10),
               "selecting in Markdown Beside the Page updates selection stats", "\(String(describing: controller.selectionStats))")
        controller.toggleSource()
        expect(controller.selectionStats == nil, "closing Markdown Beside the Page clears stale source selection stats",
               "\(String(describing: controller.selectionStats))")

        // Selecting text inside a table cell's field editor updates selection stats.
        controller.rebuild(keepUndo: true)
        page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)
        if let bitmap = page.view.bitmapImageRepForCachingDisplay(in: page.view.bounds) {
            page.view.cacheDisplay(in: page.view.bounds, to: bitmap)
        }
        func cells(in view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? cells(in: $0) } }
        let tableCell = page.view.subviews.compactMap { $0 as? TableBlockView }.first.flatMap { cells(in: $0).first { $0.tag == 1000 } }
        if let cell = tableCell {
            window.makeFirstResponder(cell)
            if let editor = window.firstResponder as? NSTextView {
                editor.setSelectedRange(NSRange(location: 0, length: (editor.string as NSString).length))
                NotificationCenter.default.post(name: NSTextView.didChangeSelectionNotification, object: editor)
                finishQueuedWork()
                expect(controller.selectionStats == DocumentStats(words: 2, characters: 9, charactersWithoutSpaces: 8),
                       "selecting text inside a table cell updates selection stats",
                       "\(String(describing: controller.selectionStats))")
            } else {
                expect(false, "focusing a table cell gives it a field editor")
            }
        } else {
            expect(false, "the table cell is mounted on the page to test selection")
        }
        window.contentView = nil

        // Non-Markdown files: plain text and HTML (Preview vs Source).
        let plain = Page("")
        plain.controller.load(text: "Alpha beta gamma\n", filename: "notes.txt", url: nil)
        expect(plain.controller.stats == DocumentStats(words: 3, characters: 16, charactersWithoutSpaces: 14),
               "plain text files count words and characters", "\(plain.controller.stats)")
        plain.view.setSelectedRange(NSRange(location: 0, length: 10))
        finishQueuedWork()
        expect(plain.controller.selectionStats == DocumentStats(words: 2, characters: 10, charactersWithoutSpaces: 9),
               "plain text selections update selection stats", "\(String(describing: plain.controller.selectionStats))")

        let html = Page("")
        html.controller.load(text: "<script>ignored()</script><p>Hello HTML</p>", filename: "page.html", url: nil)
        expect(html.controller.stats == DocumentStats(words: 2, characters: 10, charactersWithoutSpaces: 9),
               "HTML preview counts visible text without scripts or tags", "\(html.controller.stats)")
        html.controller.htmlSource = true
        expect(html.controller.stats.words > 2, "HTML Source mode counts the raw source text", "\(html.controller.stats)")

        // ReloadPill coexistence: the floating pill yields while the transient reload notice shows.
        expect(WordCountOverlay.showsPill(wordCountEnabled: true, reloadNotice: nil)
               && !WordCountOverlay.showsPill(wordCountEnabled: true, reloadNotice: 3)
               && !WordCountOverlay.showsPill(wordCountEnabled: true, reloadNotice: 0)
               && !WordCountOverlay.showsPill(wordCountEnabled: false, reloadNotice: nil),
               "the floating word-count pill hides while ReloadPill is showing")
        let overlayHost = NSHostingView(rootView: WordCountOverlay(page: plain.controller))
        let overlayWindow = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 320, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        overlayWindow.contentView = overlayHost
        overlayHost.layoutSubtreeIfNeeded()
        finishQueuedWork()
        let sizeWithPill = overlayHost.fittingSize
        plain.controller.reloadNotice = 2
        finishQueuedWork()
        overlayHost.layoutSubtreeIfNeeded()
        let sizeDuringReload = overlayHost.fittingSize
        plain.controller.reloadNotice = nil
        finishQueuedWork()
        overlayHost.layoutSubtreeIfNeeded()
        let sizeRestored = overlayHost.fittingSize
        overlayWindow.contentView = nil
        expect(sizeWithPill.width > 80 && sizeDuringReload.width <= 24 && sizeRestored.width > 80,
               "WordCountOverlay hides its pill while a reload notice is active and restores it after",
               "visible \(sizeWithPill), reloading \(sizeDuringReload), restored \(sizeRestored)")

        // Opening the palette must not count a hidden page or selection.
        AppState.shared.showWordCount = false
        let hiddenPlain = Page("")
        hiddenPlain.controller.load(text: "Alpha beta gamma\n", filename: "notes.txt", url: nil)
        expect(hiddenPlain.controller.pageCountRuns == 0, "plain file stays uncounted while hidden before palette opens")
        hiddenPlain.view.selectAll(nil)
        let palette = Palette(page: hiddenPlain.controller, workspace: .constant(Workspace()), start: .commands)
        palette.query = "word"
        expect(palette.rows.map(\.title) == ["Word Count & Statistics", "Show Word Count"]
               && palette.rows[0].detail.isEmpty && hiddenPlain.controller.pageCountRuns == 0
               && hiddenPlain.controller.selectionCountRuns == 0,
               "the palette offers both word count commands without counting hidden statistics",
               "\(palette.rows.map { "\($0.title): \($0.detail)" })")
        palette.selected = 1
        palette.submit()
        expect(AppState.shared.showWordCount && UserDefaults.hashbrown.bool(forKey: "showWordCount"),
               "Show Word Count toggles and persists through UserDefaults.hashbrown",
               "state \(AppState.shared.showWordCount), stored \(String(describing: UserDefaults.hashbrown.object(forKey: "showWordCount")))")

        // VoiceOver accessibility and offscreen layout of WordCountPill and WordCountPopover.
        func findStatsView(_ view: NSView) -> WordCountStatsView? {
            (view as? WordCountStatsView) ?? view.subviews.lazy.compactMap(findStatsView).first
        }
        plain.view.setSelectedRange(NSRange(location: 0, length: 0))
        finishQueuedWork()
        let popHost = NSHostingView(rootView: WordCountPopover(page: plain.controller))
        let popWindow = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 360, height: 260), styleMask: [.titled], backing: .buffered, defer: false)
        popWindow.contentView = popHost
        popHost.layoutSubtreeIfNeeded()
        finishQueuedWork()
        if let statsView = findStatsView(popHost) {
            let pageTree = accessibilityTree(statsView)
            let pageRows = pageTree.filter { $0.role == NSAccessibility.Role.staticText.rawValue }.map(\.label)
            expect((statsView.accessibilityChildren()?.count ?? 0) == 4 && pageTree.count == 5
                   && pageRows == ["Words: 3", "Characters: 16", "Without spaces: 14", "Reading time: < 1 min"],
                   "page-only Document Statistics popover exposes one accessibility element per row", "\(pageTree)")

            plain.view.setSelectedRange(NSRange(location: 0, length: 10))
            finishQueuedWork()
            popHost.layoutSubtreeIfNeeded()
            let selTree = accessibilityTree(statsView)
            let selRows = selTree.filter { $0.role == NSAccessibility.Role.staticText.rawValue }.map(\.label)
            expect((statsView.accessibilityChildren()?.count ?? 0) == 4 && selTree.count == 5
                   && selRows == [
                       "Words: Selection 2, Page 3",
                       "Characters: Selection 10, Page 16",
                       "Without spaces: Selection 9, Page 14",
                       "Reading time: Selection < 1 min, Page < 1 min"
                   ],
                   "Selection | Page Document Statistics popover exposes one accessibility element per row (not three)", "\(selTree)")

            plain.view.setSelectedRange(NSRange(location: 0, length: 0))
            finishQueuedWork()
            popHost.layoutSubtreeIfNeeded()
            let backRows = accessibilityTree(statsView).filter { $0.role == NSAccessibility.Role.staticText.rawValue }.map(\.label)
            expect(backRows == ["Words: 3", "Characters: 16", "Without spaces: 14", "Reading time: < 1 min"],
                   "clearing selection updates the hosted popover back to four page-only accessibility rows", "\(backRows)")
        } else {
            expect(false, "WordCountPopover mounts its AppKit WordCountStatsView")
        }
        popWindow.contentView = nil

        for dark in [false, true] {
            plain.controller.setTheme(dark: dark)
            plain.view.setSelectedRange(NSRange(location: 0, length: 0))
            finishQueuedWork()
            let pillHost = NSHostingView(rootView: WordCountPill(page: plain.controller) {})
            let popPageHost = NSHostingView(rootView: WordCountPopover(page: plain.controller))
            plain.view.setSelectedRange(NSRange(location: 0, length: 10))
            finishQueuedWork()
            let popSelHost = NSHostingView(rootView: WordCountPopover(page: plain.controller))
            expect(pillHost.fittingSize.width > 40 && pillHost.fittingSize.height > 16
                   && popPageHost.fittingSize.width >= 240 && popPageHost.fittingSize.height > 100
                   && popSelHost.fittingSize.width >= 290 && popSelHost.fittingSize.height > 100,
                   "WordCountPill and WordCountPopover lay out cleanly in \(dark ? "dark" : "light") mode",
                   "pill \(pillHost.fittingSize), page \(popPageHost.fittingSize), sel \(popSelHost.fittingSize)")
        }
    }

    /// Continuous spell checking while editing: on in Edit for Markdown/plain text and table cells, off
    /// while reading and in code/YAML files, never underlines or suggests in code, math, link targets, or
    /// inline HTML tags (`HBKey.tag`), and picking a menu suggestion lands as an undoable edit.
    static func checkSpellChecking() {
        func spellingMarks(in textView: NSTextView) -> [(range: NSRange, text: String)] {
            let ns = textView.string as NSString
            guard ns.length > 0 else { return [] }
            if let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager {
                var out: [(NSRange, String)] = []
                let docStart = tcm.documentRange.location
                tlm.enumerateRenderingAttributes(from: docStart, reverse: false) { _, attrs, range in
                    if let val = attrs[.spellingState] as? Int, val != 0 {
                        let loc = tcm.offset(from: docStart, to: range.location)
                        let end = tcm.offset(from: docStart, to: range.endLocation)
                        if loc >= 0, end > loc, end <= ns.length {
                            let r = NSRange(location: loc, length: end - loc)
                            out.append((r, ns.substring(with: r)))
                        }
                    }
                    return true
                }
                return out
            }
            guard let lm = textView.layoutManager else { return [] }
            var out: [(NSRange, String)] = []
            var idx = 0
            while idx < ns.length {
                var eff = NSRange()
                if let val = lm.temporaryAttribute(.spellingState, atCharacterIndex: idx, effectiveRange: &eff) as? Int, val != 0 {
                    out.append((eff, ns.substring(with: eff)))
                }
                idx = max(idx + 1, NSMaxRange(eff))
            }
            return out
        }

        func waitUntil(_ condition: () -> Bool, timeout: TimeInterval = 1.5) -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() && Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03))
            }
            return condition()
        }

        func rightClickMenu(on textView: NSTextView, at charIndex: Int, in window: NSWindow) -> NSMenu? {
            let rect: NSRect
            if let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager,
               let start = tcm.location(tcm.documentRange.location, offsetBy: charIndex),
               let end = tcm.location(start, offsetBy: 1),
               let textRange = NSTextRange(location: start, end: end) {
                tlm.ensureLayout(for: tlm.documentRange)
                var found = NSRect.zero
                tlm.enumerateTextSegments(in: textRange, type: .standard) { _, frame, _, _ in
                    found = frame
                    return false
                }
                rect = found
            } else if let lm = textView.layoutManager, let tc = textView.textContainer {
                lm.ensureLayout(for: tc)
                let glyph = lm.glyphIndexForCharacter(at: charIndex)
                rect = lm.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: tc)
            } else {
                return nil
            }
            let origin = textView.textContainerOrigin
            let point = textView.convert(NSPoint(x: rect.midX + origin.x, y: rect.midY + origin.y), to: nil)
            guard let event = NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else {
                return nil
            }
            return textView.menu(for: event)
        }

        final class PanelSender: NSControl {
            var word: String
            init(_ word: String) {
                self.word = word
                super.init(frame: .zero)
                self.cell = NSCell(textCell: word)
            }
            required init?(coder: NSCoder) { fatalError() }
            override var stringValue: String {
                get { word }
                set { word = newValue }
            }
            override func selectedCell() -> NSCell? { cell }
        }

        let savedWhileTyping = AppState.shared.checkSpellingWhileTyping
        let panelFrameKeys = ["NSWindow Frame NSSpellCheckerSpellingPanel", "NSWindow Frame NSSpellCheckerSubstitutionsPanel2"]
        let savedPanelFrames = Dictionary(uniqueKeysWithValues: panelFrameKeys.map { ($0, UserDefaults.standard.object(forKey: $0)) })
        defer {
            AppState.shared.checkSpellingWhileTyping = savedWhileTyping
            // AppKit records the system spelling panel's frame in standard settings when updateSpellingPanel runs.
            for (key, value) in savedPanelFrames {
                if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
        AppState.shared.checkSpellingWhileTyping = true

        let suggestionAction = NSSelectorFromString("_changeSpellingFromMenu:")
        let ignoreAction = NSSelectorFromString("_ignoreSpellingFromMenu:")
        func hasSpellingMenu(_ menu: NSMenu?) -> Bool {
            (menu?.items ?? []).contains { $0.action == suggestionAction || $0.action == ignoreAction }
        }

        // 0. Edit → Spelling and Grammar menu descriptor, shortcuts, and live enabled state when Edit toggles.
        let showItem = NSMenuItem(title: "Show Spelling and Grammar", action: nil, keyEquivalent: ":")
        showItem.keyEquivalentModifierMask = .command
        let checkItem = NSMenuItem(title: "Check Document Now", action: nil, keyEquivalent: ";")
        checkItem.keyEquivalentModifierMask = .command
        expect(SpellingMenu.title == "Spelling and Grammar"
               && SpellingMenu.items.map(\.title) == ["Show Spelling and Grammar", "Check Document Now", "Check Spelling While Typing"]
               && SpellingMenu.items.map(\.key) == ["⌘:", "⌘;", nil]
               && HelpDocument.shortcut(showItem) == "⌘:"
               && HelpDocument.shortcut(checkItem) == "⌘;",
               "Edit → Spelling and Grammar menu defines Show Spelling and Grammar (⌘:), Check Document Now (⌘;), and Check Spelling While Typing")

        if #available(macOS 15.2, *) {
            struct SpellingCommandsHost: View {
                @ObservedObject var page: PageController
                var body: some View { HashbrownCommands.spellingMenu(for: page) }
            }
            let menuPage = Page("Please recieve here.\n")
            menuPage.controller.setEditing(false)
            let hostMenu = NSHostingMenu(rootView: SpellingCommandsHost(page: menuPage.controller))
            func menuStates() -> [(title: String, key: String, enabled: Bool)] {
                finishQueuedWork()
                hostMenu.update()
                let sub = hostMenu.items.first(where: { $0.title == SpellingMenu.title })?.submenu
                sub?.update()
                return (sub?.items ?? []).filter { !$0.isSeparatorItem }.map { ($0.title, $0.keyEquivalent, $0.isEnabled) }
            }
            let readStates = menuStates()
            expect(readStates.count == 3 && readStates.allSatisfy { !$0.enabled },
                   "Edit → Spelling and Grammar items start disabled while reading", "\(readStates)")
            menuPage.controller.setEditing(true)
            let editStates = menuStates()
            expect(editStates.map(\.title) == ["Show Spelling and Grammar", "Check Document Now", "Check Spelling While Typing"]
                   && editStates.map(\.key) == [":", ";", ""]
                   && editStates.allSatisfy(\.enabled),
                   "Edit → Spelling and Grammar items enable immediately when Edit turns on without refocusing the window", "\(editStates)")
            menuPage.controller.setEditing(false)
            let backToRead = menuStates()
            expect(backToRead.count == 3 && backToRead.allSatisfy { !$0.enabled },
                   "Edit → Spelling and Grammar items disable again when Edit turns off", "\(backToRead)")
            menuPage.controller.load(text: "let wrngcode = 1\n", filename: "sample.swift", url: nil)
            menuPage.controller.setEditing(true)
            let codeStates = menuStates()
            expect(codeStates.count == 3 && codeStates.allSatisfy { !$0.enabled },
                   "Edit → Spelling and Grammar items stay disabled when editing a source code file", "\(codeStates)")
        }

        // 0b. First-time Edit entry draws viewport underlines automatically (including at {0, 0}) with grammar off.
        let firstEditSource = "Recieve first.\n\nPlease clcik and `wrngcode`, $mathwrng$, <kbd>kbdwrng</kbd>.\n"
        let firstEditPage = Page(firstEditSource)
        let firstEditScroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        firstEditScroll.documentView = firstEditPage.view
        let firstEditWindow = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        firstEditWindow.contentView = firstEditScroll
        defer { firstEditWindow.contentView = nil }
        firstEditPage.controller.setEditing(false)
        finishQueuedWork()
        expect(!firstEditPage.view.isContinuousSpellCheckingEnabled && spellingMarks(in: firstEditPage.view).isEmpty,
               "page starts unmarked in Read mode before entering Edit")
        firstEditPage.controller.setEditing(true)
        let sawFirstEditMarks = waitUntil {
            let texts = spellingMarks(in: firstEditPage.view).map(\.text)
            return texts.contains("Recieve") && texts.contains("clcik")
        }
        let firstEditMarks = spellingMarks(in: firstEditPage.view)
        expect(sawFirstEditMarks
               && !firstEditMarks.contains { ["wrngcode", "mathwrng", "kbdwrng"].contains($0.text) },
               "entering Edit draws viewport underlines automatically on the first toggle (including at index 0) while skipping code, math, and tags",
               "\(firstEditMarks)")

        // 1. On while editing, off while reading, off for code/YAML files, and autocorrect explicitly off.
        let markdown = """
        ---
        title: frontwrng
        ---

        Please recieve and [clcik here](https://example.com) now.

        Keep `wrngcode` and `speling` clean.

        Formula $mathwrng + a^2$ here.

        Link <https://exmaple.com/urlwrng> and [docs/pathwrng.md](docs/pathwrng.md).

        Press <kbd>kbdwrng</kbd>, <code>htmlcodewrng</code>, <a href="docs/tagwrng.md">ok</a>, and un<b>be</b>lievable.

        ```swift
        let blockwrng = 1
        ```

        """
        let page = Page(markdown)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 800, height: 1200), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        window.makeFirstResponder(page.view)
        defer { window.contentView = nil }

        expect(page.view.isContinuousSpellCheckingEnabled, "continuous spell checking is on while editing Markdown")
        expect(!page.view.isAutomaticSpellingCorrectionEnabled
               && !page.view.validateUserInterfaceItem(NSMenuItem(title: "Correct Spelling Automatically", action: #selector(NSTextView.toggleAutomaticSpellingCorrection(_:)), keyEquivalent: "")),
               "autocorrect is turned off on the page")
        let pageGrammarItem = NSMenuItem(title: "Check Grammar With Spelling", action: #selector(NSTextView.toggleGrammarChecking(_:)), keyEquivalent: "")
        expect(!page.view.isGrammarCheckingEnabled
               && !page.view.validateUserInterfaceItem(pageGrammarItem)
               && pageGrammarItem.state == .off,
               "grammar checking is turned off on the page")
        expect(page.controller.canSpellCheck && page.controller.spellingTarget === page.view
               && page.view.validateUserInterfaceItem(NSMenuItem(title: "Show Spelling and Grammar", action: #selector(NSTextView.showGuessPanel(_:)), keyEquivalent: ""))
               && page.view.validateUserInterfaceItem(NSMenuItem(title: "Check Document Now", action: #selector(NSTextView.checkSpelling(_:)), keyEquivalent: "")),
               "Edit → Spelling and Grammar commands target the page while editing")

        page.view.checkSpelling(in: NSRange(location: 0, length: (page.view.string as NSString).length))
        let sawPageMarks = waitUntil {
            let texts = spellingMarks(in: page.view).map(\.text)
            return texts.contains("recieve") && texts.contains("clcik")
        }
        let marks = spellingMarks(in: page.view)
        let markedWords = marks.map(\.text)
        expect(sawPageMarks, "misspelled prose and misspelled link text are underlined while editing", "\(markedWords)")

        // None of the excluded constructs may be underlined (front matter, code span, code block, math,
        // link targets, inline HTML tags / <kbd> / <code>, or mid-word tag split `un<b>be</b>lievable`).
        let pageNS = page.view.string as NSString
        func isMarked(range: NSRange) -> Bool {
            marks.contains { NSIntersectionRange($0.range, range).length > 0 }
        }
        let frontRange = pageNS.range(of: "frontwrng")
        let codeSpanRange = pageNS.range(of: "wrngcode")
        let codeSecondSpeling = pageNS.range(of: "speling")
        let blockCodeRange = pageNS.range(of: "blockwrng")
        let urlTargetRange = pageNS.range(of: "urlwrng")
        let pathTargetRange = pageNS.range(of: "pathwrng")
        let kbdRange = pageNS.range(of: "kbdwrng")
        let htmlCodeRange = pageNS.range(of: "htmlcodewrng")
        let tagHrefRange = pageNS.range(of: "tagwrng")
        let midWordRange = pageNS.range(of: "lievable")
        var mathIndex: Int?
        page.view.textStorage?.enumerateAttribute(HBKey.math, in: NSRange(location: 0, length: pageNS.length)) { value, range, stop in
            if value != nil { mathIndex = range.location; stop.pointee = true }
        }
        expect(!isMarked(range: frontRange) && !isMarked(range: codeSpanRange) && !isMarked(range: codeSecondSpeling)
               && !isMarked(range: blockCodeRange) && !isMarked(range: urlTargetRange) && !isMarked(range: pathTargetRange)
               && !isMarked(range: kbdRange) && !isMarked(range: htmlCodeRange) && !isMarked(range: tagHrefRange)
               && !isMarked(range: midWordRange) && (mathIndex.map { !isMarked(range: NSRange(location: $0, length: 1)) } ?? false),
               "code spans, code blocks, front matter, math, link targets, and inline tags stay unmarked",
               "marks: \(marks)")

        // Check Document Now (⌘;) jumps across only prose misspellings, skipping front matter, code, math, link targets, and tags.
        page.view.setSelectedRange(NSRange(location: 0, length: 0))
        page.controller.checkNextSpelling()
        let step1 = pageNS.substring(with: page.view.selectedRange())
        page.controller.checkNextSpelling()
        let step2 = pageNS.substring(with: page.view.selectedRange())
        page.controller.checkNextSpelling()
        let step3 = pageNS.substring(with: page.view.selectedRange())
        expect([step1, step2, step3] == ["recieve", "clcik", "recieve"],
               "Check Document Now (⌘;) steps only through prose misspellings and skips excluded ranges",
               "\([step1, step2, step3])")

        // Show Spelling and Grammar (⌘:) keeps an already-selected misspelling first before advancing,
        // while advancing past a valid word or an excluded code word.
        let proseRecieveCheck = pageNS.range(of: "recieve")
        page.view.setSelectedRange(proseRecieveCheck)
        page.view.checkNextMisspelling(preferSelection: true)
        let keptSelected = pageNS.substring(with: page.view.selectedRange())
        page.view.setSelectedRange(pageNS.range(of: "Please"))
        page.view.checkNextMisspelling(preferSelection: true)
        let fromValid = pageNS.substring(with: page.view.selectedRange())
        page.view.setSelectedRange(codeSpanRange)
        page.view.checkNextMisspelling(preferSelection: true)
        let fromCode = pageNS.substring(with: page.view.selectedRange())
        expect(keptSelected == "recieve" && fromValid == "recieve" && fromCode == "recieve",
               "Show Spelling and Grammar (⌘:) shows an already-selected prose misspelling first and advances past valid or excluded selections",
               "kept=\(keptSelected), fromValid=\(fromValid), fromCode=\(fromCode)")

        // Defense-in-depth: direct setSpellingState calls on skipped ranges (and grammar marks on prose) are rejected.
        let spellingFlag = NSAttributedString.SpellingState.spelling.rawValue
        let grammarFlag = NSAttributedString.SpellingState.grammar.rawValue
        page.view.setSpellingState(spellingFlag, range: codeSpanRange)
        page.view.setSpellingState(spellingFlag, range: blockCodeRange)
        page.view.setSpellingState(spellingFlag, range: tagHrefRange)
        page.view.setSpellingState(spellingFlag, range: pathTargetRange)
        if let mathIndex {
            page.view.setSpellingState(spellingFlag, range: NSRange(location: mathIndex, length: 1))
        }
        let pleaseRange = pageNS.range(of: "Please")
        page.view.setSpellingState(grammarFlag, range: pleaseRange)
        let afterDirect = spellingMarks(in: page.view)
        expect(!afterDirect.contains { NSIntersectionRange($0.range, codeSpanRange).length > 0 }
               && !afterDirect.contains { NSIntersectionRange($0.range, blockCodeRange).length > 0 }
               && !afterDirect.contains { NSIntersectionRange($0.range, tagHrefRange).length > 0 }
               && !afterDirect.contains { NSIntersectionRange($0.range, pathTargetRange).length > 0 }
               && !afterDirect.contains { NSIntersectionRange($0.range, pleaseRange).length > 0 },
               "setSpellingState refuses to mark code, math, link targets, inline tags, or grammar", "\(afterDirect)")

        // Right-clicking skipped ranges offers no spelling suggestions; right-clicking prose misspelling does.
        let proseRecieveRange = pageNS.range(of: "recieve")
        expect(hasSpellingMenu(rightClickMenu(on: page.view, at: proseRecieveRange.location + 2, in: window)),
               "right-clicking a misspelled prose word offers spelling suggestions")
        expect(!hasSpellingMenu(rightClickMenu(on: page.view, at: codeSecondSpeling.location + 2, in: window))
               && !hasSpellingMenu(rightClickMenu(on: page.view, at: blockCodeRange.location + 2, in: window))
               && !hasSpellingMenu(rightClickMenu(on: page.view, at: pathTargetRange.location + 2, in: window))
               && !hasSpellingMenu(rightClickMenu(on: page.view, at: kbdRange.location + 2, in: window)),
               "right-clicking code, link targets, or inline tags offers no spelling suggestions")

        // Check Spelling While Typing toggle turns underlines off and back on, persists via UserDefaults.hashbrown,
        // syncs with toggleContinuousSpellChecking:, and still lets Check Document Now run on demand.
        AppState.shared.checkSpellingWhileTyping = false
        expect(!page.view.isContinuousSpellCheckingEnabled && spellingMarks(in: page.view).isEmpty
               && UserDefaults.hashbrown.object(forKey: "checkSpellingWhileTyping") as? Bool == false
               && page.controller.canSpellCheck,
               "turning Check Spelling While Typing off clears underlines and persists while keeping manual check enabled",
               "enabled \(page.view.isContinuousSpellCheckingEnabled), marks \(spellingMarks(in: page.view)), stored \(String(describing: UserDefaults.hashbrown.object(forKey: "checkSpellingWhileTyping"))), manual \(page.controller.canSpellCheck)")
        page.view.setSelectedRange(NSRange(location: 0, length: 0))
        page.controller.checkNextSpelling()
        expect(pageNS.substring(with: page.view.selectedRange()) == "recieve",
               "Check Document Now (⌘;) still jumps to misspellings when Check Spelling While Typing is off")
        page.view.toggleContinuousSpellChecking(nil)
        expect(AppState.shared.checkSpellingWhileTyping && page.view.isContinuousSpellCheckingEnabled,
               "toggling continuous spell checking restores Check Spelling While Typing on the page")

        // Turning a marked misspelled word into a code span clears its underline immediately.
        page.view.checkSpelling(in: proseRecieveRange)
        _ = waitUntil { spellingMarks(in: page.view).contains { $0.text == "recieve" } }
        page.view.setSelectedRange(proseRecieveRange)
        page.controller.toggleCode()
        expect(!spellingMarks(in: page.view).contains { NSIntersectionRange($0.range, proseRecieveRange).length > 0 },
               "formatting a misspelled word as code clears its spelling underline")
        page.controller.toggleCode()

        // Leaving Edit mode disables continuous spell checking, clears all underlines, and disables menu commands.
        page.controller.setEditing(false)
        expect(!page.view.isContinuousSpellCheckingEnabled && spellingMarks(in: page.view).isEmpty
               && !page.controller.canSpellCheck && page.controller.spellingTarget == nil,
               "reading mode disables spell checking, leaves the page unmarked, and clears the menu target",
               "enabled \(page.view.isContinuousSpellCheckingEnabled), marks \(spellingMarks(in: page.view))")
        expect(!hasSpellingMenu(rightClickMenu(on: page.view, at: proseRecieveRange.location + 2, in: window)),
               "reading mode context menu offers no spelling suggestions")

        // Plain text enables spell checking while editing; code and YAML files stay off even while editing.
        let nonMD = Page("")
        nonMD.controller.load(text: "Please recieve here.\n", filename: "notes.txt", url: nil)
        nonMD.controller.setEditing(true)
        expect(nonMD.view.isContinuousSpellCheckingEnabled && nonMD.controller.spellingTarget === nonMD.view,
               "plain text turns spell checking on and targets the page while editing")
        nonMD.controller.setEditing(false)
        expect(!nonMD.view.isContinuousSpellCheckingEnabled && nonMD.controller.spellingTarget == nil,
               "plain text turns spell checking off while reading")
        nonMD.controller.load(text: "let wrngcode = 1\n", filename: "sample.swift", url: nil)
        nonMD.controller.setEditing(true)
        expect(!nonMD.view.isContinuousSpellCheckingEnabled && nonMD.controller.spellingTarget == nil,
               "source code files leave spell checking off while editing")
        nonMD.controller.load(text: "title: frontwrng\n", filename: "config.yaml", url: nil)
        nonMD.controller.setEditing(true)
        expect(!nonMD.view.isContinuousSpellCheckingEnabled && nonMD.controller.spellingTarget == nil,
               "YAML files leave spell checking off while editing")

        // 2. Picking a spelling suggestion from HBTextView's menu AND accepting a change via the Spelling
        //    and Grammar panel (`changeSpelling:`) both go through shouldChangeText/didChangeText as undoable edits.
        let editSource = "Keep untouched.\n\nPlease **recieve** here.\n"
        let editPage = Page(editSource)
        let editWindow = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        editWindow.contentView = editPage.view
        editWindow.makeFirstResponder(editPage.view)
        defer { editWindow.contentView = nil }
        editPage.view.undoManager?.groupsByEvent = false
        editPage.view.checkSpelling(in: NSRange(location: 0, length: (editPage.view.string as NSString).length))
        _ = waitUntil { spellingMarks(in: editPage.view).contains { $0.text == "recieve" } }
        let badInEdit = (editPage.view.string as NSString).range(of: "recieve")
        if let menu = rightClickMenu(on: editPage.view, at: badInEdit.location + 2, in: editWindow),
           let suggestion = menu.items.first(where: { $0.action == suggestionAction && $0.title.lowercased() == "receive" }) {
            editPage.view.undoManager?.beginUndoGrouping()
            NSApp.sendAction(suggestion.action!, to: suggestion.target, from: suggestion)
            editPage.view.undoManager?.endUndoGrouping()
            expectSaved(editPage, "Keep untouched.\n\nPlease **receive** here.\n",
                        "picking a page spelling suggestion updates the document through the bridge and keeps bold")
            expect(editPage.view.undoManager?.canUndo == true, "a picked page spelling suggestion is undoable")
            editPage.view.undoManager?.undo()
            expectSaved(editPage, editSource, "undoing a picked page spelling suggestion restores the original Markdown")
        } else {
            expect(false, "right-clicking 'recieve' on the page offers the 'receive' suggestion")
        }

        // Spelling and Grammar panel path: Check Document Now (⌘;) selects 'recieve', then changeSpelling: replaces it.
        editPage.view.setSelectedRange(NSRange(location: 0, length: 0))
        editPage.controller.checkNextSpelling()
        expect((editPage.view.string as NSString).substring(with: editPage.view.selectedRange()) == "recieve",
               "Check Document Now selects the misspelled bold word on the page")
        editPage.view.undoManager?.beginUndoGrouping()
        editPage.view.changeSpelling(PanelSender("receive"))
        editPage.view.undoManager?.endUndoGrouping()
        expectSaved(editPage, "Keep untouched.\n\nPlease **receive** here.\n",
                    "accepting a fix from the Spelling and Grammar panel updates the document through the bridge and keeps bold")
        expect(editPage.view.undoManager?.canUndo == true, "a Spelling and Grammar panel change is undoable")
        editPage.view.undoManager?.undo()
        expectSaved(editPage, editSource, "undoing a Spelling and Grammar panel change restores the original Markdown")

        // Leaving Edit ignores stale changeSpelling: messages from an open panel.
        editPage.controller.setEditing(false)
        editPage.view.setSelectedRange(badInEdit)
        editPage.view.changeSpelling(PanelSender("receive"))
        expectSaved(editPage, editSource, "changeSpelling does nothing while reading")

        // 3. Table cells (TableFieldEditor): off while reading, on while editing, autocorrect off, skips code/math/link targets/tags,
        //    and both right-click suggestions and Spelling panel changeSpelling: update the table and undo cleanly.
        let tableSource = "| Note | Untouched |\n| --- | --- |\n| Please recieve `wrngcode`, [clcik](docs/pathwrng.md), $mathwrng$, <kbd>kbdwrng</kbd> today. | $100 |\n"
        let tablePage = Page(tableSource)
        let tableWindow = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        tableWindow.contentView = tablePage.view
        defer { tableWindow.contentView = nil }

        func mountAndFindBodyCell(on p: Page) -> LinkField? {
            p.view.layoutManager?.ensureLayout(for: p.view.textContainer!)
            if let bmp = p.view.bitmapImageRepForCachingDisplay(in: p.view.bounds) {
                p.view.cacheDisplay(in: p.view.bounds, to: bmp)
            }
            func fields(in view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? fields(in: $0) } }
            return p.view.subviews.compactMap { $0 as? TableBlockView }.first.flatMap { fields(in: $0).first { $0.tag == 1000 } }
        }

        // In Read mode, focusing a table cell keeps TableFieldEditor spell checking and autocorrect off.
        tablePage.controller.setEditing(false)
        if let readCell = mountAndFindBodyCell(on: tablePage) {
            tableWindow.makeFirstResponder(readCell)
            if let readEditor = tableWindow.firstResponder as? TableFieldEditor {
                expect(!readEditor.isContinuousSpellCheckingEnabled && !readEditor.isAutomaticSpellingCorrectionEnabled
                       && spellingMarks(in: readEditor).isEmpty,
                       "table cell field editor leaves spell checking and autocorrect off while reading")
            } else {
                expect(false, "focusing a read-only table cell yields its TableFieldEditor")
            }
        } else {
            expect(false, "table cell mounts in Read mode")
        }

        // In Edit mode, TableFieldEditor enables spell checking, disables autocorrect, skips excluded spans, and applies fixes.
        tablePage.controller.setEditing(true)
        tablePage.view.undoManager?.groupsByEvent = false
        if let editCell = mountAndFindBodyCell(on: tablePage) {
            tableWindow.makeFirstResponder(editCell)
            if let editor = tableWindow.firstResponder as? TableFieldEditor {
                expect(editor.isContinuousSpellCheckingEnabled, "table cell field editor turns spell checking on while editing")
                expect(!editor.isAutomaticSpellingCorrectionEnabled
                       && !editor.validateUserInterfaceItem(NSMenuItem(title: "Correct Spelling Automatically", action: #selector(NSTextView.toggleAutomaticSpellingCorrection(_:)), keyEquivalent: "")),
                       "autocorrect is turned off in table cells")
                let cellGrammarItem = NSMenuItem(title: "Check Grammar With Spelling", action: #selector(NSTextView.toggleGrammarChecking(_:)), keyEquivalent: "")
                expect(!editor.isGrammarCheckingEnabled
                       && !editor.validateUserInterfaceItem(cellGrammarItem)
                       && cellGrammarItem.state == .off,
                       "grammar checking is turned off in table cells")
                expect(tablePage.controller.spellingTarget === editor,
                       "Edit → Spelling and Grammar targets the active table cell editor when focused")
                let cellNS = editor.string as NSString
                editor.setSelectedRange(NSRange(location: cellNS.length, length: 0))
                let sawCellMarks = waitUntil {
                    let texts = spellingMarks(in: editor).map(\.text)
                    return texts.contains("recieve") && texts.contains("clcik")
                }
                let cellMarks = spellingMarks(in: editor)
                let cellCode = cellNS.range(of: "`wrngcode`")
                let cellPath = cellNS.range(of: "pathwrng")
                let cellMath = cellNS.range(of: "mathwrng")
                let cellKbd = cellNS.range(of: "kbdwrng")
                expect(sawCellMarks && cellMarks.map(\.text) == ["recieve", "clcik"]
                       && !cellMarks.contains { NSIntersectionRange($0.range, cellCode).length > 0 }
                       && !cellMarks.contains { NSIntersectionRange($0.range, cellPath).length > 0 }
                       && !cellMarks.contains { NSIntersectionRange($0.range, cellMath).length > 0 }
                       && !cellMarks.contains { NSIntersectionRange($0.range, cellKbd).length > 0 },
                       "table cell underlines prose misspellings while skipping code, link targets, math, and inline tags",
                       "\(cellMarks)")

                // Check Document Now (⌘;) inside a table cell steps only through prose misspellings.
                editor.setSelectedRange(NSRange(location: 0, length: 0))
                tablePage.controller.checkNextSpelling()
                let cellStep1 = cellNS.substring(with: editor.selectedRange())
                tablePage.controller.checkNextSpelling()
                let cellStep2 = cellNS.substring(with: editor.selectedRange())
                tablePage.controller.checkNextSpelling()
                let cellStep3 = cellNS.substring(with: editor.selectedRange())
                expect([cellStep1, cellStep2, cellStep3] == ["recieve", "clcik", "recieve"],
                       "Check Document Now in a table cell skips code, link targets, math, and tags",
                       "\([cellStep1, cellStep2, cellStep3])")

                // Show Spelling and Grammar (⌘:) inside a table cell keeps an already-selected misspelling first.
                editor.setSelectedRange(cellNS.range(of: "recieve"))
                editor.checkNextCellMisspelling(preferSelection: true)
                expect(cellNS.substring(with: editor.selectedRange()) == "recieve",
                       "Show Spelling and Grammar (⌘:) keeps an already-selected misspelling in a table cell")

                // Right-clicking inside the cell's code span offers no spelling suggestions.
                expect(!hasSpellingMenu(rightClickMenu(on: editor, at: cellCode.location + 3, in: tableWindow)),
                       "right-clicking a code span in a table cell offers no spelling suggestions")

                // Picking a suggestion in the table cell updates the document, preserves the untouched cell, and is undoable.
                let typoRange = cellNS.range(of: "recieve")
                let expectedTable = "| Note | Untouched |\n| --- | --- |\n| Please receive `wrngcode`, [clcik](docs/pathwrng.md), $mathwrng$, <kbd>kbdwrng</kbd> today. | $100 |\n"
                if let cellMenu = rightClickMenu(on: editor, at: typoRange.location + 2, in: tableWindow),
                   let suggestion = cellMenu.items.first(where: { $0.action == suggestionAction && $0.title.lowercased() == "receive" }) {
                    tablePage.view.undoManager?.beginUndoGrouping()
                    NSApp.sendAction(suggestion.action!, to: suggestion.target, from: suggestion)
                    tablePage.view.undoManager?.endUndoGrouping()
                    expectSaved(tablePage, expectedTable,
                                "picking a table cell spelling suggestion updates the document and keeps untouched cells")
                    tableWindow.makeFirstResponder(tablePage.view)
                    finishQueuedWork()
                    expect(tablePage.view.undoManager?.canUndo == true, "a picked table cell spelling suggestion is undoable")
                    tablePage.view.undoManager?.undo()
                    expectSaved(tablePage, tableSource, "undoing a picked table cell spelling suggestion restores the cell")
                } else {
                    expect(false, "right-clicking 'recieve' in a table cell offers the 'receive' suggestion")
                }

                // Panel changeSpelling: path inside a table cell also updates the document and undoes cleanly.
                finishQueuedWork()
                if let panelCell = mountAndFindBodyCell(on: tablePage) {
                    tableWindow.makeFirstResponder(panelCell)
                    if let panelEditor = tableWindow.firstResponder as? TableFieldEditor {
                        panelEditor.setSelectedRange(NSRange(location: 0, length: 0))
                        tablePage.controller.checkNextSpelling()
                        tablePage.view.undoManager?.beginUndoGrouping()
                        panelEditor.changeSpelling(PanelSender("receive"))
                        tablePage.view.undoManager?.endUndoGrouping()
                        expectSaved(tablePage, expectedTable,
                                    "accepting a Spelling panel fix in a table cell updates the document and keeps untouched cells")
                        tableWindow.makeFirstResponder(tablePage.view)
                        finishQueuedWork()
                        tablePage.view.undoManager?.undo()
                        expectSaved(tablePage, tableSource,
                                    "undoing a Spelling panel fix in a table cell restores the cell")
                    } else {
                        expect(false, "re-focusing the table cell for panel edit yields its TableFieldEditor")
                    }
                } else {
                    expect(false, "table cell remounts after undo for panel edit check")
                }
            } else {
                expect(false, "focusing an editable table cell yields its TableFieldEditor")
            }
        } else {
            expect(false, "table cell mounts in Edit mode")
        }

        // 4. Callouts (CalloutBlockView.body sharing TableFieldCell): off while reading, on while editing,
        //    autocorrect and grammar off, skips code spans, fenced code blocks, math, link targets, and tags,
        //    and right-click + Spelling panel fixes update the document and undo cleanly.
        let calloutSource = """
        | Col |
        | --- |
        | Row |

        > [!NOTE]
        > Please recieve `wrngcode`, [clcik](docs/pathwrng.md), $mathwrng$, <kbd>kbdwrng</kbd>.
        >
        > ```swift
        > let blockwrng = 1
        > ```

        """
        let calloutPage = Page(calloutSource)
        let calloutWindow = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        calloutWindow.contentView = calloutPage.view
        defer { calloutWindow.contentView = nil }

        func mountAndFindCalloutBody(on p: Page) -> LinkField? {
            p.view.layoutManager?.ensureLayout(for: p.view.textContainer!)
            if let bmp = p.view.bitmapImageRepForCachingDisplay(in: p.view.bounds) {
                p.view.cacheDisplay(in: p.view.bounds, to: bmp)
            }
            func fields(in view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? fields(in: $0) } }
            return p.view.subviews.compactMap { $0 as? CalloutBlockView }.first.flatMap { fields(in: $0).first }
        }

        // Read mode: callout body field editor leaves spell checking, autocorrect, and grammar off.
        calloutPage.controller.setEditing(false)
        if let readBody = mountAndFindCalloutBody(on: calloutPage),
           let readEditor = readBody.cell?.fieldEditor(for: readBody) as? TableFieldEditor {
            expect(!readEditor.isContinuousSpellCheckingEnabled
                   && !readEditor.isAutomaticSpellingCorrectionEnabled
                   && !readEditor.isGrammarCheckingEnabled
                   && spellingMarks(in: readEditor).isEmpty,
                   "callout body field editor leaves spell checking, autocorrect, and grammar off while reading")
        } else {
            expect(false, "callout body mounts and uses TableFieldEditor in Read mode")
        }

        // Edit mode: callout body turns spell checking on, keeps autocorrect and grammar off, skips excluded spans,
        // supports ⌘:/⌘;, and applies right-click and panel fixes with one-step undo.
        calloutPage.controller.setEditing(true)
        calloutPage.view.undoManager?.groupsByEvent = false
        if let editBody = mountAndFindCalloutBody(on: calloutPage) {
            calloutWindow.makeFirstResponder(editBody)
            if let editor = calloutWindow.firstResponder as? TableFieldEditor {
                let calloutGrammarItem = NSMenuItem(title: "Check Grammar With Spelling", action: #selector(NSTextView.toggleGrammarChecking(_:)), keyEquivalent: "")
                expect(editor.isContinuousSpellCheckingEnabled
                       && !editor.isAutomaticSpellingCorrectionEnabled
                       && !editor.isGrammarCheckingEnabled
                       && !editor.validateUserInterfaceItem(calloutGrammarItem)
                       && calloutGrammarItem.state == .off
                       && calloutPage.controller.spellingTarget === editor,
                       "callout body enables spell checking, disables autocorrect and grammar, and becomes the spelling target while editing")

                let bodyNS = editor.string as NSString
                let sawCalloutMarks = waitUntil {
                    let texts = spellingMarks(in: editor).map(\.text)
                    return texts.contains("recieve") && texts.contains("clcik")
                }
                let bodyMarks = spellingMarks(in: editor)
                let bodyCode = bodyNS.range(of: "`wrngcode`")
                let bodyPath = bodyNS.range(of: "pathwrng")
                let bodyMath = bodyNS.range(of: "mathwrng")
                let bodyKbd = bodyNS.range(of: "kbdwrng")
                let bodyFence = bodyNS.range(of: "blockwrng")
                expect(sawCalloutMarks && bodyMarks.map(\.text) == ["recieve", "clcik"]
                       && !bodyMarks.contains { NSIntersectionRange($0.range, bodyCode).length > 0 }
                       && !bodyMarks.contains { NSIntersectionRange($0.range, bodyPath).length > 0 }
                       && !bodyMarks.contains { NSIntersectionRange($0.range, bodyMath).length > 0 }
                       && !bodyMarks.contains { NSIntersectionRange($0.range, bodyKbd).length > 0 }
                       && !bodyMarks.contains { NSIntersectionRange($0.range, bodyFence).length > 0 },
                       "callout body underlines prose misspellings while skipping code spans, fenced code, link targets, math, and tags",
                       "\(bodyMarks)")

                // ⌘; skips excluded spans and ⌘: keeps an already-selected misspelling.
                editor.setSelectedRange(NSRange(location: 0, length: 0))
                calloutPage.controller.checkNextSpelling()
                let cStep1 = bodyNS.substring(with: editor.selectedRange())
                editor.checkNextCellMisspelling(preferSelection: true)
                let cKept = bodyNS.substring(with: editor.selectedRange())
                calloutPage.controller.checkNextSpelling()
                let cStep2 = bodyNS.substring(with: editor.selectedRange())
                calloutPage.controller.checkNextSpelling()
                let cStep3 = bodyNS.substring(with: editor.selectedRange())
                expect([cStep1, cKept, cStep2, cStep3] == ["recieve", "recieve", "clcik", "recieve"],
                       "Check Document Now and Show Spelling and Grammar step through only prose misspellings in a callout",
                       "\([cStep1, cKept, cStep2, cStep3])")

                // Right-clicking code inside the callout offers no spelling suggestions.
                expect(!hasSpellingMenu(rightClickMenu(on: editor, at: bodyCode.location + 3, in: calloutWindow)),
                       "right-clicking a code span in a callout offers no spelling suggestions")

                // Picking a suggestion updates the saved Markdown and undoes cleanly.
                let expectedCallout = calloutSource.replacingOccurrences(of: "Please recieve", with: "Please receive")
                let cTypoRange = bodyNS.range(of: "recieve")
                if let calloutMenu = rightClickMenu(on: editor, at: cTypoRange.location + 2, in: calloutWindow),
                   let suggestion = calloutMenu.items.first(where: { $0.action == suggestionAction && $0.title.lowercased() == "receive" }) {
                    calloutPage.view.undoManager?.beginUndoGrouping()
                    NSApp.sendAction(suggestion.action!, to: suggestion.target, from: suggestion)
                    calloutPage.view.undoManager?.endUndoGrouping()
                    expectSaved(calloutPage, expectedCallout,
                                "picking a spelling suggestion in a callout updates the document")
                    calloutWindow.makeFirstResponder(calloutPage.view)
                    finishQueuedWork()
                    expect(calloutPage.view.undoManager?.canUndo == true, "a picked callout spelling suggestion is undoable")
                    calloutPage.view.undoManager?.undo()
                    finishQueuedWork()
                    expectSaved(calloutPage, calloutSource, "undoing a picked callout spelling suggestion restores the callout")
                } else {
                    expect(false, "right-clicking 'recieve' in a callout offers the 'receive' suggestion")
                }

                // Panel changeSpelling: inside a callout also updates the document and undoes cleanly.
                if let panelBody = mountAndFindCalloutBody(on: calloutPage) {
                    calloutWindow.makeFirstResponder(panelBody)
                    if let panelEditor = calloutWindow.firstResponder as? TableFieldEditor {
                        panelEditor.setSelectedRange(NSRange(location: 0, length: 0))
                        calloutPage.controller.checkNextSpelling()
                        calloutPage.view.undoManager?.beginUndoGrouping()
                        panelEditor.changeSpelling(PanelSender("receive"))
                        calloutPage.view.undoManager?.endUndoGrouping()
                        expectSaved(calloutPage, expectedCallout,
                                    "accepting a Spelling panel fix in a callout updates the document")
                        calloutWindow.makeFirstResponder(calloutPage.view)
                        finishQueuedWork()
                        calloutPage.view.undoManager?.undo()
                        finishQueuedWork()
                        expectSaved(calloutPage, calloutSource,
                                    "undoing a Spelling panel fix in a callout restores the callout")
                    } else {
                        expect(false, "re-focusing callout body for panel edit yields its TableFieldEditor")
                    }
                } else {
                    expect(false, "callout body remounts after undo for panel edit check")
                }
            } else {
                expect(false, "focusing an editable callout body yields its TableFieldEditor")
            }
        } else {
            expect(false, "callout body mounts in Edit mode")
        }

        // 5. Large 300 KB code-heavy page: Check Document Now (⌘;) skips code blocks without passing them
        //    to NSSpellChecker, finding the trailing prose misspelling in a small, fixed number of calls.
        let codeBlock = """
        ```swift
        func wrngidentfier(misspeldArg: Int) -> String {
            let anotherwrng = "badtokn1 badtokn2 badtokn3 badtokn4 badtokn5"
            let morewrng = "spelingerr1 spelingerr2 spelingerr3 spelingerr4"
            return anotherwrng + morewrng
        }
        ```

        """
        let repeatedCode = String(repeating: codeBlock, count: 1_500)
        let bigSource = repeatedCode + "Final recieve here.\n"
        expect(bigSource.utf8.count > 300_000, "generated code-heavy test page exceeds 300 KB", "\(bigSource.utf8.count) bytes")
        let bigPage = Page(bigSource)
        bigPage.view.setSelectedRange(NSRange(location: 0, length: 0))
        bigPage.view.spellingCheckCalls = 0
        bigPage.controller.checkNextSpelling()
        let bigFound = (bigPage.view.string as NSString).substring(with: bigPage.view.selectedRange())
        let bigCalls = bigPage.view.spellingCheckCalls
        expect(bigFound == "recieve" && bigCalls >= 1 && bigCalls <= 2,
               "Check Document Now (⌘;) on a 300 KB code-heavy page finds the trailing prose misspelling in at most 2 spell-checker calls",
               "found=\(bigFound), calls=\(bigCalls)")

        let allCodePage = Page(repeatedCode)
        allCodePage.view.setSelectedRange(NSRange(location: 0, length: 0))
        allCodePage.view.spellingCheckCalls = 0
        allCodePage.controller.checkNextSpelling()
        expect(allCodePage.view.spellingCheckCalls == 0,
               "Check Document Now (⌘;) on an all-code 300 KB page makes 0 spell-checker calls",
               "calls=\(allCodePage.view.spellingCheckCalls)")

        // 6. SourceTextView (Markdown Beside the Page): autocorrect and grammar explicitly off, and typing in
        //    the source pane (`sourceEdited`) underlines newly typed misspellings on the page even next to
        //    HBTextView's caret.
        let standaloneSource = SourceTextView()
        let srcAutoItem = NSMenuItem(title: "Correct Spelling Automatically", action: #selector(NSTextView.toggleAutomaticSpellingCorrection(_:)), keyEquivalent: "")
        let srcGrammarItem = NSMenuItem(title: "Check Grammar With Spelling", action: #selector(NSTextView.toggleGrammarChecking(_:)), keyEquivalent: "")
        expect(!standaloneSource.isAutomaticSpellingCorrectionEnabled
               && !standaloneSource.isGrammarCheckingEnabled
               && !standaloneSource.validateUserInterfaceItem(srcAutoItem)
               && !standaloneSource.validateUserInterfaceItem(srcGrammarItem),
               "SourceTextView disables autocorrect and grammar checking explicitly")

        func findViews<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
            guard let view else { return [] }
            return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { findViews(type, in: $0) }
        }
        do {
            let splitWindow = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 960, height: 640),
                                       styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            splitWindow.isReleasedWhenClosed = false
            let splitHost = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: "Last paragraph wrod thier\n")), fileURL: nil))
            splitWindow.contentView = splitHost
            var mountedSplitController: PageController?
            defer {
                mountedSplitController?.setEditing(false)
                splitWindow.contentView = nil
                splitWindow.close()
            }
            let splitReady = waitUntil { !findViews(HBTextView.self, in: splitWindow.contentView).isEmpty }
            if splitReady, let splitPageView = findViews(HBTextView.self, in: splitWindow.contentView).first,
               let splitController = splitPageView.page {
                mountedSplitController = splitController
                splitController.setEditing(true)
                splitController.toggleSource()
                let sawSource = waitUntil {
                    splitWindow.layoutIfNeeded()
                    return !findViews(SourceTextView.self, in: splitWindow.contentView).isEmpty
                }
                if sawSource, let liveSource = findViews(SourceTextView.self, in: splitWindow.contentView).first {
                    expect(!liveSource.isAutomaticSpellingCorrectionEnabled && !liveSource.isGrammarCheckingEnabled,
                           "Markdown Beside the Page (SourceTextView) disables autocorrect and grammar checking in a document window")
                    // Place the page caret at the end of "Last paragraph wrod thier" and focus SourceTextView,
                    // then append " thier wrod" via sourceEdited: both "thier" and both "wrod" must be underlined.
                    let beforeLen = (splitPageView.string as NSString).length
                    splitPageView.setSelectedRange(NSRange(location: beforeLen, length: 0))
                    splitWindow.makeFirstResponder(liveSource)
                    splitController.sourceEdited("Last paragraph wrod thier thier wrod\n")
                    let sawSplitMarks = waitUntil {
                        let texts = spellingMarks(in: splitPageView).map(\.text)
                        return texts.filter { $0 == "thier" }.count == 2 && texts.filter { $0 == "wrod" }.count == 2
                    }
                    expect(sawSplitMarks,
                           "misspellings typed in Markdown Beside the Page are underlined on the page even next to the page caret",
                           "\(spellingMarks(in: splitPageView))")
                } else {
                    expect(false, "Markdown Beside the Page creates a SourceTextView when toggled on")
                }
            } else {
                expect(false, "document window mounts HBTextView for source-pane spell checks")
            }
        }

        // 7. ⌘; / ⌘: parity with underlines (automatic language flags "grammer" identically to requestChecking,
        //    including single-sentence, multi-paragraph, grammar-mixed, table cell, callout, inline-tag-split,
        //    and 4 KB chunk-boundary cases).
        do {
            let singleGrammer = Page("Second with grammer here.\n")
            singleGrammer.view.setSelectedRange(NSRange(location: 0, length: 0))
            singleGrammer.controller.checkNextSpelling()
            let g1 = (singleGrammer.view.string as NSString).substring(with: singleGrammer.view.selectedRange())
            singleGrammer.view.checkNextMisspelling(preferSelection: true)
            let g1Kept = (singleGrammer.view.string as NSString).substring(with: singleGrammer.view.selectedRange())
            expect(g1 == "grammer" && g1Kept == "grammer",
                   "Check Document Now (⌘;) and Show Spelling and Grammar (⌘:) land on 'grammer' on a single sentence",
                   "step=\(g1), kept=\(g1Kept)")

            let twoPara = Page("First paragraph.\n\nSecond with grammer here.\n")
            twoPara.view.setSelectedRange(NSRange(location: 0, length: 0))
            twoPara.controller.checkNextSpelling()
            let g2 = (twoPara.view.string as NSString).substring(with: twoPara.view.selectedRange())
            expect(g2 == "grammer",
                   "Check Document Now (⌘;) lands on 'grammer' on a two-paragraph page", g2)

            let grammarMixed = Page("Their is a grammer mistake here, and this sentence have bad grammar.\n")
            grammarMixed.view.setSelectedRange(NSRange(location: 0, length: 0))
            grammarMixed.controller.checkNextSpelling()
            let g3a = (grammarMixed.view.string as NSString).substring(with: grammarMixed.view.selectedRange())
            grammarMixed.controller.checkNextSpelling()
            let g3b = (grammarMixed.view.string as NSString).substring(with: grammarMixed.view.selectedRange())
            expect(g3a == "grammer" && g3b == "grammer",
                   "Check Document Now (⌘;) stops only on 'grammer' and skips grammar-only errors",
                   "\([g3a, g3b])")

            let cellGrammerSource = """
            | Col |
            | --- |
            | Second with grammer here. |

            > [!NOTE]
            > Second with grammer here.

            """
            let cellGrammerPage = Page(cellGrammerSource)
            let cellGrammerWindow = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 900, height: 600),
                                             styleMask: [.titled], backing: .buffered, defer: false)
            cellGrammerWindow.contentView = cellGrammerPage.view
            defer { cellGrammerWindow.contentView = nil }
            cellGrammerPage.controller.setEditing(true)
            cellGrammerPage.view.layoutManager?.ensureLayout(for: cellGrammerPage.view.textContainer!)
            if let bmp = cellGrammerPage.view.bitmapImageRepForCachingDisplay(in: cellGrammerPage.view.bounds) {
                cellGrammerPage.view.cacheDisplay(in: cellGrammerPage.view.bounds, to: bmp)
            }
            func allLinkFields(in view: NSView) -> [LinkField] {
                view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? allLinkFields(in: $0) }
            }
            var tableHit = ""
            if let tView = cellGrammerPage.view.subviews.compactMap({ $0 as? TableBlockView }).first,
               let tCell = allLinkFields(in: tView).first(where: { $0.tag == 1000 }) {
                cellGrammerWindow.makeFirstResponder(tCell)
                if let editor = cellGrammerWindow.firstResponder as? TableFieldEditor {
                    editor.setSelectedRange(NSRange(location: 0, length: 0))
                    cellGrammerPage.controller.checkNextSpelling()
                    tableHit = (editor.string as NSString).substring(with: editor.selectedRange())
                }
            }
            var calloutHit = ""
            if let cView = cellGrammerPage.view.subviews.compactMap({ $0 as? CalloutBlockView }).first,
               let cBody = allLinkFields(in: cView).first {
                cellGrammerWindow.makeFirstResponder(cBody)
                if let editor = cellGrammerWindow.firstResponder as? TableFieldEditor {
                    editor.setSelectedRange(NSRange(location: 0, length: 0))
                    cellGrammerPage.controller.checkNextSpelling()
                    calloutHit = (editor.string as NSString).substring(with: editor.selectedRange())
                }
            }
            expect(tableHit == "grammer" && calloutHit == "grammer",
                   "Check Document Now (⌘;) lands on 'grammer' in both table cells and callouts",
                   "table=\(tableHit), callout=\(calloutHit)")

            let tagGrammer = Page("Second with gram<b>mer</b> here and un<b>be</b>lievable too.\n")
            let tagNS = tagGrammer.view.string as NSString
            let merRange = tagNS.range(of: "mer")
            tagGrammer.view.checkSpelling(in: NSRange(location: 0, length: tagNS.length))
            expect(waitUntil {
                let marks = spellingMarks(in: tagGrammer.view).map(\.text)
                return marks.contains("gram") && marks.contains("mer") && !marks.contains("lievable")
            }, "a misspelling split by tags is underlined on both sides")
            let lievableRange = tagNS.range(of: "lievable")
            expect(!tagGrammer.view.isValidWordAcrossInlineTags(merRange)
                   && tagGrammer.view.isValidWordAcrossInlineTags(lievableRange),
                   "inline-tag word joining keeps 'gram<b>mer</b>' misspelled while accepting 'un<b>be</b>lievable'")

            // Chunk-edge parity: a misspelling straddling the 4 KB chunk edge is found accurately.
            let filler = String(repeating: "Clean prose words fill the page nicely. ", count: 102)
            let edgePage = Page(filler + "grammer end.\n")
            edgePage.view.setSelectedRange(NSRange(location: 0, length: 0))
            edgePage.controller.checkNextSpelling()
            let edgeHit = (edgePage.view.string as NSString).substring(with: edgePage.view.selectedRange())
            expect(edgeHit == "grammer",
                   "Check Document Now (⌘;) finds a misspelling at the 4 KB chunk boundary", edgeHit)
        }

        // Shut down earlier mounted Edit views before simulating a cold SpellService so their deferred AppKit
        // NSTextCheckingController timers cannot fire mid-check and mark SpellService ready prematurely.
        tablePage.controller.setEditing(false)
        calloutPage.controller.setEditing(false)
        tableWindow.contentView = nil
        calloutWindow.contentView = nil

        // 8. Cold spell service readiness gate: an orthography-only empty reply (`dominantLanguage == "en"`,
        //    zero `.spelling` results) is never cached as checked; once the canary flags "recieve", both
        //    pre-existing and typed-while-cold words on the page and in table/callout cells get underlined.
        do {
            // Page starts in Edit. Finish its initial spell requests before simulating a cold service.
            let coldPage = Page("Please recieve this.\n\n> [!NOTE]\n> Callout mispeled word.\n")
            let coldScroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
            coldScroll.documentView = coldPage.view
            let coldWindow = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 800, height: 600),
                                      styleMask: [.titled], backing: .buffered, defer: false)
            coldWindow.contentView = coldScroll
            defer { coldWindow.contentView = nil }

            coldPage.controller.setEditing(false)
            finishQueuedWork()

            var coldAttempts = 0
            SpellService.shared.resetForTesting(delays: [0.04, 0.04, 0.04]) { attempt, completion in
                coldAttempts = attempt + 1
                if attempt < 2 {
                    let canaryLen = (SpellService.canaryText as NSString).length
                    DispatchQueue.global().async {
                        let ortho = NSOrthography.defaultOrthography(forLanguage: "en")
                        let onlyOrtho = NSTextCheckingResult.orthographyCheckingResult(
                            range: NSRange(location: 0, length: canaryLen),
                            orthography: ortho
                        )
                        completion([onlyOrtho])
                    }
                } else {
                    let text = SpellService.canaryText
                    _ = NSSpellChecker.shared.requestChecking(
                        of: text,
                        range: NSRange(location: 0, length: (text as NSString).length),
                        types: HBTextView.spellingOnlyCheckingTypes,
                        options: [:],
                        inSpellDocumentWithTag: NSSpellChecker.uniqueSpellDocumentTag()
                    ) { _, results, _, _ in
                        completion(results)
                    }
                }
            }
            defer {
                SpellService.shared.markWarmForTesting()
            }

            coldPage.controller.setEditing(true)
            coldPage.view.layoutManager?.ensureLayout(for: coldPage.view.textContainer!)
            if let bmp = coldPage.view.bitmapImageRepForCachingDisplay(in: coldPage.view.bounds) {
                coldPage.view.cacheDisplay(in: coldPage.view.bounds, to: bmp)
            }

            // While cold (attempts 0..1), the page must NOT cache `lastCheckedVisibleRange`.
            let stayedUncachedWhileCold = waitUntil({ coldAttempts >= 1 }, timeout: 1.0)
                && !SpellService.shared.isReady
                && coldPage.view.lastCheckedVisibleRange.length == 0

            // Wait for the canary to retry through two orthography-only cold failures and succeed on attempt 2,
            // underlining pre-existing "recieve" automatically with no further user input.
            let recoveredPage = waitUntil({
                SpellService.shared.isReady && spellingMarks(in: coldPage.view).map(\.text).contains("recieve")
            }, timeout: 4.0)
            expect(stayedUncachedWhileCold && recoveredPage && coldAttempts >= 3,
                   "cold spell service does not cache empty orthography-only replies and underlines the page once the canary succeeds",
                   "uncached=\(stayedUncachedWhileCold), recovered=\(recoveredPage), attempts=\(coldAttempts), marks=\(spellingMarks(in: coldPage.view))")

            // Typing while still cold also leaves nothing falsely cached and underlines both pre-existing and typed words once ready.
            SpellService.shared.resetForTesting(delays: [0.04, 0.04]) { attempt, completion in
                if attempt < 1 {
                    let canaryLen = (SpellService.canaryText as NSString).length
                    DispatchQueue.global().async {
                        let ortho = NSOrthography.defaultOrthography(forLanguage: "en")
                        let onlyOrtho = NSTextCheckingResult.orthographyCheckingResult(
                            range: NSRange(location: 0, length: canaryLen),
                            orthography: ortho
                        )
                        completion([onlyOrtho])
                    }
                } else {
                    let text = SpellService.canaryText
                    _ = NSSpellChecker.shared.requestChecking(
                        of: text,
                        range: NSRange(location: 0, length: (text as NSString).length),
                        types: HBTextView.spellingOnlyCheckingTypes,
                        options: [:],
                        inSpellDocumentWithTag: NSSpellChecker.uniqueSpellDocumentTag()
                    ) { _, results, _, _ in
                        completion(results)
                    }
                }
            }
            coldPage.controller.setEditing(false)
            finishQueuedWork()
            coldPage.controller.setEditing(true)
            let endLoc = (coldPage.view.string as NSString).length
            coldPage.view.setSelectedRange(NSRange(location: endLoc, length: 0))
            coldPage.type(" wrngcold")
            let recoveredWithTyped = waitUntil({
                let texts = spellingMarks(in: coldPage.view).map(\.text)
                return SpellService.shared.isReady && texts.contains("recieve") && texts.contains("wrngcold")
            }, timeout: 3.0)
            expect(recoveredWithTyped,
                   "words typed while the spell service is cold are underlined alongside pre-existing prose once ready",
                   "ready=\(SpellService.shared.isReady), marks=\(spellingMarks(in: coldPage.view))")

            // Same cold-gate guarantee for TableFieldEditor (callout body).
            var cellColdAttempts = 0
            SpellService.shared.resetForTesting(delays: [0.04, 0.04]) { attempt, completion in
                cellColdAttempts = attempt + 1
                if attempt < 1 {
                    let canaryLen = (SpellService.canaryText as NSString).length
                    DispatchQueue.global().async {
                        let ortho = NSOrthography.defaultOrthography(forLanguage: "en")
                        let onlyOrtho = NSTextCheckingResult.orthographyCheckingResult(
                            range: NSRange(location: 0, length: canaryLen),
                            orthography: ortho
                        )
                        completion([onlyOrtho])
                    }
                } else {
                    let text = SpellService.canaryText
                    _ = NSSpellChecker.shared.requestChecking(
                        of: text,
                        range: NSRange(location: 0, length: (text as NSString).length),
                        types: HBTextView.spellingOnlyCheckingTypes,
                        options: [:],
                        inSpellDocumentWithTag: NSSpellChecker.uniqueSpellDocumentTag()
                    ) { _, results, _, _ in
                        completion(results)
                    }
                }
            }
            func calloutFields(in view: NSView) -> [LinkField] {
                view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? calloutFields(in: $0) }
            }
            if let callout = coldPage.view.subviews.compactMap({ $0 as? CalloutBlockView }).first,
               let body = calloutFields(in: callout).first {
                coldWindow.makeFirstResponder(body)
                if let editor = coldWindow.firstResponder as? TableFieldEditor {
                    let cellUncached = waitUntil({ cellColdAttempts >= 1 }, timeout: 1.0)
                        && !SpellService.shared.isReady
                        && editor.lastCheckedCellText == nil
                    let recoveredCell = waitUntil({
                        SpellService.shared.isReady && spellingMarks(in: editor).map(\.text).contains("mispeled")
                    }, timeout: 3.0)
                    expect(cellUncached && recoveredCell && cellColdAttempts >= 2,
                           "table and callout field editors do not cache cold empty replies and underline once SpellService is ready",
                           "uncached=\(cellUncached), recovered=\(recoveredCell), attempts=\(cellColdAttempts), marks=\(spellingMarks(in: editor))")
                } else {
                    expect(false, "cold-service callout focus yields TableFieldEditor")
                }
            } else {
                expect(false, "cold-service page mounts CalloutBlockView")
            }

            // 8b. Recently-cold post-ready timeout recovery: after the gate is ready from a cold start,
            //     an orthography-only empty reply to an as-you-type check (from a later XPC timeout) triggers
            //     a canary-verified paragraph re-check and underlines the typed word. Once warm, empty replies
            //     schedule zero canary calls.
            SpellService.shared.markWarmForTesting()
            let postReadyPage = Page("Clean intro.\n\nLast paragraph wrngafter ")
            let postReadyScroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
            postReadyScroll.documentView = postReadyPage.view
            let postReadyWindow = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 800, height: 600),
                                           styleMask: [.titled], backing: .buffered, defer: false)
            postReadyWindow.contentView = postReadyScroll
            defer { postReadyWindow.contentView = nil }
            postReadyPage.controller.setEditing(true)
            // Let both initial requestSpellCheck and AppKit's ~0.85s deferred NSTextCheckingController pass
            // settle completely before simulating a post-ready as-you-type timeout.
            _ = waitUntil({ postReadyPage.view.lastCheckedVisibleRange.length > 0 }, timeout: 2.0)
            let settleDeadline = Date().addingTimeInterval(1.5)
            while Date() < settleDeadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02))
            }
            finishQueuedWork()

            var confirmCalls = 0
            SpellService.shared.resetForTesting(recentlyCold: true) { attempt, completion in
                confirmCalls += 1
                if attempt < 2 {
                    let canaryLen = (SpellService.canaryText as NSString).length
                    DispatchQueue.global().async {
                        let ortho = NSOrthography.defaultOrthography(forLanguage: "en")
                        let onlyOrtho = NSTextCheckingResult.orthographyCheckingResult(
                            range: NSRange(location: 0, length: canaryLen),
                            orthography: ortho
                        )
                        completion([onlyOrtho])
                    }
                } else {
                    let text = SpellService.canaryText
                    _ = NSSpellChecker.shared.requestChecking(
                        of: text,
                        range: NSRange(location: 0, length: (text as NSString).length),
                        types: HBTextView.spellingOnlyCheckingTypes,
                        options: [:],
                        inSpellDocumentWithTag: NSSpellChecker.uniqueSpellDocumentTag()
                    ) { _, results, _, _ in
                        completion(results)
                    }
                }
            }
            SpellService.shared.markReady()

            let postNS = postReadyPage.view.string as NSString
            let lastParaRange = postNS.paragraphRange(for: postNS.range(of: "wrngafter"))
            // Simulate AppKit's as-you-type check timing out and delivering only an orthography result.
            postReadyPage.view.clearSpellingMarks(in: NSRange(location: 0, length: postNS.length))
            let timedOutOrtho = NSOrthography.defaultOrthography(forLanguage: "en")
            let timedOutResult = NSTextCheckingResult.orthographyCheckingResult(
                range: NSRange(location: 0, length: lastParaRange.length),
                orthography: timedOutOrtho
            )
            postReadyPage.view.handleTextCheckingResults(
                [timedOutResult],
                forRange: lastParaRange,
                types: HBTextView.spellingOnlyCheckingTypes,
                options: [:],
                orthography: timedOutOrtho,
                wordCount: 3
            )
            let postReadyRecovered = waitUntil({
                spellingMarks(in: postReadyPage.view).map(\.text).contains("wrngafter")
            }, timeout: 4.5)
            expect(postReadyRecovered && confirmCalls >= 3,
                   "recently-cold orthography-only typing reply triggers canary-verified re-check and underlines the word",
                   "recovered=\(postReadyRecovered), confirmCalls=\(confirmCalls), marks=\(spellingMarks(in: postReadyPage.view))")

            // Once warm (not recently cold), an empty orthography-only typing reply does zero extra canary work.
            var warmConfirmCalls = 0
            SpellService.shared.markWarmForTesting()
            SpellService.shared.probeOverride = { _, completion in
                warmConfirmCalls += 1
                completion([])
            }
            postReadyPage.view.clearSpellingMarks(in: NSRange(location: 0, length: postNS.length))
            postReadyPage.view.handleTextCheckingResults(
                [timedOutResult],
                forRange: lastParaRange,
                types: HBTextView.spellingOnlyCheckingTypes,
                options: [:],
                orthography: timedOutOrtho,
                wordCount: 3
            )
            _ = waitUntil({ warmConfirmCalls > 0 }, timeout: 0.7)
            let warmMarks = spellingMarks(in: postReadyPage.view).map(\.text)
            expect(!SpellService.shared.isRecentlyCold && warmConfirmCalls == 0 && warmMarks.isEmpty,
                   "warm empty typing replies incur zero recently-cold canary or re-check work",
                   "recentlyCold=\(SpellService.shared.isRecentlyCold), warmConfirmCalls=\(warmConfirmCalls), marks=\(warmMarks)")
            SpellService.shared.markWarmForTesting()
        }

        // 9. Callout editing stability: leaving a wrapped table cell defers its shrink to `.default` run-loop
        //    mode (never shifting a callout below it mid-click during `.eventTracking`), and re-focusing a
        //    callout on the same turn does not clobber the active editor.
        do {
            let layoutSource = """
            | Name | Note |
            | --- | --- |
            | Cell wrng | `cellcode` |

            > [!NOTE] Heads up
            > Callout body text

            """
            let layoutPage = Page(layoutSource)
            let layoutWindow = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 900, height: 640),
                                        styleMask: [.titled], backing: .buffered, defer: false)
            layoutWindow.contentView = layoutPage.view
            defer { layoutWindow.contentView = nil }
            layoutPage.controller.setEditing(true)
            layoutPage.view.layoutManager?.ensureLayout(for: layoutPage.view.textContainer!)
            if let bmp = layoutPage.view.bitmapImageRepForCachingDisplay(in: layoutPage.view.bounds) {
                layoutPage.view.cacheDisplay(in: layoutPage.view.bounds, to: bmp)
            }
            func allFields(in view: NSView) -> [LinkField] {
                view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? allFields(in: $0) }
            }
            if let table = layoutPage.view.subviews.compactMap({ $0 as? TableBlockView }).first,
               let cell = allFields(in: table).first(where: { $0.tag == 1000 }),
               let callout = layoutPage.view.subviews.compactMap({ $0 as? CalloutBlockView }).first,
               let body = allFields(in: callout).first {
                layoutWindow.makeFirstResponder(cell)
                if let editor = layoutWindow.firstResponder as? TableFieldEditor {
                    editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                    // A link's address, which is there only while the cell is edited: plain words no longer make
                    // the table taller for the time they're typed, since the column widens for them.
                    editor.insertText(" [more](https://example.com/" + String(repeating: "a-long-address/", count: 8) + ")", replacementRange: editor.selectedRange())
                }
                finishQueuedWork()
                let yWhileTall = callout.frame.origin.y
                let tableTall = table.frame.height
                // Click transitions focus from the tall table cell to the callout below it.
                layoutWindow.makeFirstResponder(body)
                // Pump `.eventTracking` (the mode active between mouseDown and mouseUp): callout must NOT jump.
                let trackEnd = Date().addingTimeInterval(0.05)
                while Date() < trackEnd {
                    RunLoop.main.run(mode: .eventTracking, before: Date().addingTimeInterval(0.01))
                }
                let yDuringTracking = callout.frame.origin.y
                // Once `.default` mode runs (after mouseUp), the table shrinks cleanly.
                finishQueuedWork()
                let tableAfter = table.frame.height
                expect(tableTall > tableAfter + 10 && abs(yDuringTracking - yWhileTall) < 0.5,
                       "leaving a wrapped table cell defers shrinking until after mouse-tracking so a callout below does not jump mid-click",
                       "tableTall=\(tableTall), tableAfter=\(tableAfter), yWhileTall=\(yWhileTall), yDuringTracking=\(yDuringTracking)")

                // Re-focusing the callout immediately after an unchanged blur must not clobber the active edit.
                layoutWindow.makeFirstResponder(layoutPage.view)
                layoutWindow.makeFirstResponder(body)
                if let activeEditor = layoutWindow.firstResponder as? TableFieldEditor {
                    activeEditor.setSelectedRange(NSRange(location: (activeEditor.string as NSString).length, length: 0))
                    activeEditor.insertText(" kept", replacementRange: activeEditor.selectedRange())
                    finishQueuedWork()
                    expect(layoutWindow.firstResponder === activeEditor
                           && activeEditor.string == "Callout body text kept"
                           && layoutPage.saved.contains("Callout body text kept"),
                           "re-focusing a callout on the same turn keeps its active editor and typed characters",
                           "editor=\(activeEditor.string), saved=\(layoutPage.saved)")
                } else {
                    expect(false, "re-focusing callout body immediately after blur yields TableFieldEditor")
                }
            } else {
                expect(false, "table and callout mount for layout stability check")
            }
        }

        // 10. Misspelled first word on a fresh line stays marked as typing continues (warm DocumentView,
        //     human pacing and burst, with front matter / heading separators at the top of the document,
        //     while code spans on later lines stay excluded and multi-line callouts keep line-start marks).
        do {
            func mergedSpellingWords(in textView: NSTextView) -> [String] {
                let ns = textView.string as NSString
                guard ns.length > 0 else { return [] }
                var raw: [NSRange] = []
                if let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager {
                    let docStart = tcm.documentRange.location
                    tlm.enumerateRenderingAttributes(from: docStart, reverse: false) { _, attrs, range in
                        if let val = attrs[.spellingState] as? Int, val == NSAttributedString.SpellingState.spelling.rawValue {
                            let loc = tcm.offset(from: docStart, to: range.location)
                            let end = tcm.offset(from: docStart, to: range.endLocation)
                            if loc >= 0, end > loc, end <= ns.length {
                                raw.append(NSRange(location: loc, length: end - loc))
                            }
                        }
                        return true
                    }
                } else if let lm = textView.layoutManager {
                    var idx = 0
                    while idx < ns.length {
                        var eff = NSRange()
                        if let val = lm.temporaryAttribute(.spellingState, atCharacterIndex: idx, effectiveRange: &eff) as? Int,
                           val == NSAttributedString.SpellingState.spelling.rawValue {
                            raw.append(eff)
                        }
                        idx = max(idx + 1, NSMaxRange(eff))
                    }
                }
                var merged: [NSRange] = []
                for r in raw {
                    if let last = merged.last, NSMaxRange(last) == r.location {
                        merged[merged.count - 1] = NSRange(location: last.location, length: last.length + r.length)
                    } else {
                        merged.append(r)
                    }
                }
                return merged.map { ns.substring(with: $0) }
            }

            let lineStartDoc = """
            ---
            title: frontwrng
            ---

            # Heading

            Last paragraph here.

            """
            let lsWindow = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 960, height: 760),
                                    styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            lsWindow.isReleasedWhenClosed = false
            lsWindow.contentView = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: lineStartDoc)), fileURL: nil))
            defer {
                lsWindow.contentView = nil
                lsWindow.close()
            }
            let lsReady = waitUntil { !findViews(HBTextView.self, in: lsWindow.contentView).isEmpty }
            if lsReady, let lsTV = findViews(HBTextView.self, in: lsWindow.contentView).first, let lsPage = lsTV.page {
                lsPage.setEditing(true)
                finishQueuedWork()

                func pump(_ duration: TimeInterval) {
                    let until = Date().addingTimeInterval(duration)
                    while Date() < until {
                        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
                    }
                }

                // Case A: fresh line via insertNewline:, human-paced first word followed by more words.
                lsTV.setSelectedRange(NSRange(location: (lsTV.string as NSString).length, length: 0))
                lsTV.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                for ch in "caseawrng " {
                    lsTV.insertText(String(ch), replacementRange: lsTV.selectedRange())
                    pump(0.03)
                }
                for ch in "and then more words " {
                    lsTV.insertText(String(ch), replacementRange: lsTV.selectedRange())
                    pump(0.025)
                }
                let sawCaseA = waitUntil({ mergedSpellingWords(in: lsTV).contains("caseawrng") }, timeout: 2.0)

                // Case B: fresh line via insertNewline:, burst first word, wait for mark, then keep typing.
                lsTV.doCommand(by: #selector(NSResponder.insertNewline(_:)))
                for ch in "casebwrng " {
                    lsTV.insertText(String(ch), replacementRange: lsTV.selectedRange())
                }
                let sawCaseBFirst = waitUntil({ mergedSpellingWords(in: lsTV).contains("casebwrng") }, timeout: 2.0)
                for ch in "and then more words " {
                    lsTV.insertText(String(ch), replacementRange: lsTV.selectedRange())
                    pump(0.025)
                }
                pump(0.4)
                let afterBothWords = mergedSpellingWords(in: lsTV)
                expect(sawCaseA && sawCaseBFirst
                       && afterBothWords.contains("caseawrng")
                       && afterBothWords.contains("casebwrng")
                       && !afterBothWords.contains("frontwrng"),
                       "misspelled first word of a line stays marked at human speed and after burst typing as typing continues",
                       "sawCaseA=\(sawCaseA), sawCaseBFirst=\(sawCaseBFirst), words=\(afterBothWords)")
            } else {
                expect(false, "DocumentView mounts HBTextView for line-start typing check")
            }

            // Multi-line callout: code span at offset 0 of line 1 must not suppress a line-start misspelling on line 2.
            let multiCallout = Page("> [!NOTE]\n> `lineonecode` ok\n")
            let multiWindow = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 900, height: 600),
                                       styleMask: [.titled], backing: .buffered, defer: false)
            multiWindow.contentView = multiCallout.view
            defer { multiWindow.contentView = nil }
            multiCallout.controller.setEditing(true)
            multiCallout.view.layoutManager?.ensureLayout(for: multiCallout.view.textContainer!)
            if let bmp = multiCallout.view.bitmapImageRepForCachingDisplay(in: multiCallout.view.bounds) {
                multiCallout.view.cacheDisplay(in: multiCallout.view.bounds, to: bmp)
            }
            if let cView = multiCallout.view.subviews.compactMap({ $0 as? CalloutBlockView }).first,
               let cBody = findViews(LinkField.self, in: cView).first {
                multiWindow.makeFirstResponder(cBody)
                if let editor = multiWindow.firstResponder as? TableFieldEditor {
                    editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                    for ch in "\ncalloutwrng and more words " {
                        editor.insertText(String(ch), replacementRange: editor.selectedRange())
                    }
                    let sawCalloutLine2 = waitUntil({
                        let words = mergedSpellingWords(in: editor)
                        return words.contains("calloutwrng") && !words.contains("lineonecode")
                    }, timeout: 2.0)
                    expect(sawCalloutLine2,
                           "multi-line callout keeps line-2 start misspelling marked while skipping line-1 code span",
                           "\(mergedSpellingWords(in: editor))")
                } else {
                    expect(false, "multi-line callout focus yields TableFieldEditor")
                }
            } else {
                expect(false, "multi-line callout mounts CalloutBlockView")
            }
        }

        // 11. Chunk and viewport cap word-boundary snapping (32 K single-paragraph ⌘; straddle and
        //     16 K single-paragraph checkVisibleSpelling cap straddle).
        do {
            // Builds clean English prose of exact UTF-16 length ending with a space (never slices a word).
            func cleanPrefix(length target: Int) -> String {
                let unit = "Clean prose words fill this single long paragraph nicely. "
                var out = ""
                out.reserveCapacity(target + 8)
                while out.utf16.count + unit.utf16.count <= target - 10 {
                    out += unit
                }
                while target - out.utf16.count >= 8 {
                    out += "clean "
                }
                switch target - out.utf16.count {
                case 2: out += "a "
                case 3: out += "an "
                case 4: out += "the "
                case 5: out += "word "
                case 6: out += "clean "
                case 7: out += "in the "
                default: break
                }
                return out
            }

            // 32 K single paragraph: "zqxwbadword" straddling index 32,768 at multiple shifts must be selected whole.
            let word = "zqxwbadword"
            let unit = "Clean prose words fill this single long paragraph nicely. "
            var straddleHits: [Int: String] = [:]
            for shift in [-9, -6, -3, 0, 3] {
                let targetOffset = 32_768 + shift
                let prefix = cleanPrefix(length: targetOffset)
                let para = prefix + word + " trailing clean words here.\n"
                let bigParaPage = Page(para)
                bigParaPage.view.setSelectedRange(NSRange(location: 0, length: 0))
                bigParaPage.controller.checkNextSpelling()
                let sel = bigParaPage.view.selectedRange()
                straddleHits[shift] = (bigParaPage.view.string as NSString).substring(with: sel)
            }
            expect(straddleHits.values.allSatisfy { $0 == word },
                   "Check Document Now (⌘;) selects a misspelled word whole when straddling index 32,768 in a single paragraph",
                   "\(straddleHits)")

            // 16 K viewport cap: a single paragraph >16,000 chars with a misspelling straddling index 16,000
            // must mark the whole word (never a fragment), and a valid word straddling 16,000 must not be split/marked.
            let capPrefix = cleanPrefix(length: 15_996)
            let capBadPara = capPrefix + word + " " + String(repeating: unit, count: 40) + "\n"
            let capBadPage = Page(capBadPara)
            let capBadWindow = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 900, height: 12000),
                                        styleMask: [.titled], backing: .buffered, defer: false)
            capBadWindow.contentView = capBadPage.view
            defer { capBadWindow.contentView = nil }
            capBadPage.view.layoutManager?.ensureLayout(for: capBadPage.view.textContainer!)
            capBadPage.controller.setEditing(false)
            capBadPage.controller.setEditing(true)
            let sawWhole16K = waitUntil({
                spellingMarks(in: capBadPage.view).map(\.text).contains(word)
            }, timeout: 2.5)
            let marks16KBad = spellingMarks(in: capBadPage.view).map(\.text)

            let capValidPara = capPrefix + "comfortable " + String(repeating: unit, count: 40) + "\n"
            let capValidPage = Page(capValidPara)
            let capValidWindow = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 900, height: 12000),
                                          styleMask: [.titled], backing: .buffered, defer: false)
            capValidWindow.contentView = capValidPage.view
            defer { capValidWindow.contentView = nil }
            capValidPage.view.layoutManager?.ensureLayout(for: capValidPage.view.textContainer!)
            capValidPage.controller.setEditing(false)
            capValidPage.controller.setEditing(true)
            _ = waitUntil({ capValidPage.view.lastCheckedVisibleRange.length > 0 }, timeout: 2.5)
            let marks16KValid = spellingMarks(in: capValidPage.view).map(\.text)
            let capBadCheckedLen = capBadPage.view.lastCheckedVisibleRange.length
            let capBadTotalLen = (capBadPage.view.string as NSString).length
            expect(sawWhole16K && marks16KBad == [word] && marks16KValid.isEmpty
                   && capBadCheckedLen > 16_000 && capBadCheckedLen < capBadTotalLen,
                   "viewport 16,000-character cap snaps to a word boundary (marks straddling misspelling whole, never splits valid words)",
                   "bad=\(marks16KBad), valid=\(marks16KValid), checkedLen=\(capBadCheckedLen), totalLen=\(capBadTotalLen)")
        }
    }

    /// Standalone cold-session spell check (`--cold-spell`) designed to run in a throwaway VM clone
    /// with a locked screen (no screen, clicks, or Accessibility). Opens a fixture page in a real
    /// `DocumentView` offscreen, enters Edit, waits up to 10 s for marks on the page, in a table cell,
    /// and in a callout, types a misspelled word and checks again, and verifies zero grammar marks.
    static func checkColdSpell() -> Bool {
        let totalStart = CFAbsoluteTimeGetCurrent()
        let panelFrameKeys = ["NSWindow Frame NSSpellCheckerSpellingPanel", "NSWindow Frame NSSpellCheckerSubstitutionsPanel2"]
        let savedPanelFrames = Dictionary(uniqueKeysWithValues: panelFrameKeys.map { ($0, UserDefaults.standard.object(forKey: $0)) })
        defer {
            for (key, value) in savedPanelFrames {
                if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
        AppState.shared.checkSpellingWhileTyping = true

        func marksByState(in textView: NSTextView) -> (spelling: [(range: NSRange, text: String)], grammar: [(range: NSRange, text: String)]) {
            let ns = textView.string as NSString
            guard ns.length > 0 else { return ([], []) }
            var raw: [(range: NSRange, state: Int)] = []
            if let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager {
                let docStart = tcm.documentRange.location
                tlm.enumerateRenderingAttributes(from: docStart, reverse: false) { _, attrs, range in
                    if let val = attrs[.spellingState] as? Int, val != 0 {
                        let loc = tcm.offset(from: docStart, to: range.location)
                        let end = tcm.offset(from: docStart, to: range.endLocation)
                        if loc >= 0, end > loc, end <= ns.length {
                            raw.append((NSRange(location: loc, length: end - loc), val))
                        }
                    }
                    return true
                }
            } else if let lm = textView.layoutManager {
                var idx = 0
                while idx < ns.length {
                    var eff = NSRange()
                    if let val = lm.temporaryAttribute(.spellingState, atCharacterIndex: idx, effectiveRange: &eff) as? Int, val != 0 {
                        raw.append((eff, val))
                    }
                    idx = max(idx + 1, NSMaxRange(eff))
                }
            }
            // Merge adjacent character runs that share the same spellingState (AppKit often applies marks per character).
            var merged: [(range: NSRange, state: Int)] = []
            for item in raw {
                if let last = merged.last, last.state == item.state, NSMaxRange(last.range) == item.range.location {
                    merged[merged.count - 1].range = NSRange(location: last.range.location, length: last.range.length + item.range.length)
                } else {
                    merged.append(item)
                }
            }
            let spellingFlag = NSAttributedString.SpellingState.spelling.rawValue
            let grammarFlag = NSAttributedString.SpellingState.grammar.rawValue
            let spelling = merged.filter { $0.state == spellingFlag }.map { ($0.range, ns.substring(with: $0.range)) }
            let grammar = merged.filter { $0.state == grammarFlag }.map { ($0.range, ns.substring(with: $0.range)) }
            return (spelling, grammar)
        }

        func findViews<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
            guard let view else { return [] }
            return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { findViews(type, in: $0) }
        }

        func waitUpTo(_ timeout: TimeInterval, until condition: () -> Bool) -> TimeInterval {
            let start = CFAbsoluteTimeGetCurrent()
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() && Date() < deadline {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
            }
            return CFAbsoluteTimeGetCurrent() - start
        }

        let fixture = """
        # Heading

        Prose with a recieve mistake and `codewrng` and $mathwrng$ and [labelwrng](https://example.com/pathwrng).

        Their is a grammer mistake here, and this sentence have bad grammar.

        | Name | Note |
        | --- | --- |
        | Cell recieve `cellcode` | ok |

        > [!NOTE] Heads up
        > Callout mispeled word and `calloutcode`.

        Last paragraph here.

        """

        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 960, height: 760),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: fixture)), fileURL: nil))
        defer {
            window.contentView = nil
            window.close()
        }

        _ = waitUpTo(5.0) { !findViews(HBTextView.self, in: window.contentView).isEmpty }
        guard let tv = findViews(HBTextView.self, in: window.contentView).first, let page = tv.page else {
            print("cold-spell: FAIL could not mount HBTextView in DocumentView")
            return false
        }

        func mountWidgets() {
            window.layoutIfNeeded()
            tv.layoutManager?.ensureLayout(for: tv.textContainer!)
            if let bmp = tv.bitmapImageRepForCachingDisplay(in: tv.bounds) {
                tv.cacheDisplay(in: tv.bounds, to: bmp)
            }
        }

        mountWidgets()
        page.setEditing(true)
        mountWidgets()

        // 1. Wait up to 10 s for initial page spelling marks after entering Edit.
        let pageElapsed = waitUpTo(10.0) { !marksByState(in: tv).spelling.isEmpty }
        let pageResult = marksByState(in: tv)
        let pageWords = pageResult.spelling.map(\.text)
        print(String(format: "cold-spell: page_initial=%d (%.2fs) words=%@ grammar=%d",
                     pageWords.count, pageElapsed, "\(pageWords)", pageResult.grammar.count))

        // 2. Focus the table cell and wait up to 10 s for table cell spelling marks.
        var cellWords: [String] = []
        var cellGrammar = 0
        var cellElapsed: TimeInterval = 0
        if let table = findViews(TableBlockView.self, in: tv).first,
           let cell = findViews(LinkField.self, in: table).first(where: { $0.tag == 1000 }) {
            window.makeFirstResponder(cell)
            if let editor = window.firstResponder as? TableFieldEditor {
                cellElapsed = waitUpTo(10.0) { !marksByState(in: editor).spelling.isEmpty }
                let r = marksByState(in: editor)
                cellWords = r.spelling.map(\.text)
                cellGrammar = r.grammar.count
            }
        }
        print(String(format: "cold-spell: table_cell=%d (%.2fs) words=%@ grammar=%d",
                     cellWords.count, cellElapsed, "\(cellWords)", cellGrammar))

        // 3. Focus the callout body and wait up to 10 s for callout spelling marks.
        var calloutWords: [String] = []
        var calloutGrammar = 0
        var calloutElapsed: TimeInterval = 0
        if let callout = findViews(CalloutBlockView.self, in: tv).first,
           let body = findViews(LinkField.self, in: callout).first {
            window.makeFirstResponder(body)
            if let editor = window.firstResponder as? TableFieldEditor {
                calloutElapsed = waitUpTo(10.0) { !marksByState(in: editor).spelling.isEmpty }
                let r = marksByState(in: editor)
                calloutWords = r.spelling.map(\.text)
                calloutGrammar = r.grammar.count
            }
        }
        print(String(format: "cold-spell: callout=%d (%.2fs) words=%@ grammar=%d",
                     calloutWords.count, calloutElapsed, "\(calloutWords)", calloutGrammar))

        // 4. Return focus to the page, type a misspelled word, and wait up to 10 s for it to be underlined.
        window.makeFirstResponder(tv)
        finishQueuedWork()
        let end = (tv.string as NSString).length
        tv.setSelectedRange(NSRange(location: end, length: 0))
        for ch in " wrngtyped " {
            tv.insertText(String(ch), replacementRange: tv.selectedRange())
        }
        let typeElapsed = waitUpTo(10.0) {
            marksByState(in: tv).spelling.contains { $0.text == "wrngtyped" }
        }
        let afterType = marksByState(in: tv)
        let afterTypeWords = afterType.spelling.map(\.text)
        let typedMarked = afterTypeWords.contains("wrngtyped")
        print(String(format: "cold-spell: page_after_type=%d (%.2fs) typed_marked=%@ words=%@ grammar=%d",
                     afterTypeWords.count, typeElapsed, "\(typedMarked)", "\(afterTypeWords)", afterType.grammar.count))

        // 5. Start a fresh line via insertNewline:, type a misspelled first word followed by more words,
        //    and verify the first word stays marked (catches relative-range filtering bugs too).
        tv.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        for ch in "caseawrng " {
            tv.insertText(String(ch), replacementRange: tv.selectedRange())
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.03))
        }
        for ch in "and then more words " {
            tv.insertText(String(ch), replacementRange: tv.selectedRange())
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.025))
        }
        let lineStartElapsed = waitUpTo(10.0) {
            marksByState(in: tv).spelling.contains { $0.text == "caseawrng" }
        }
        let afterLineStart = marksByState(in: tv)
        let afterLineStartWords = afterLineStart.spelling.map(\.text)
        let lineStartMarked = afterLineStartWords.contains("caseawrng")
        print(String(format: "cold-spell: line_start=%d (%.2fs) line_start_marked=%@ words=%@ grammar=%d",
                     afterLineStartWords.count, lineStartElapsed, "\(lineStartMarked)", "\(afterLineStartWords)", afterLineStart.grammar.count))

        let totalGrammar = pageResult.grammar.count + cellGrammar + calloutGrammar + afterType.grammar.count + afterLineStart.grammar.count
        let excluded: Set<String> = ["codewrng", "mathwrng", "pathwrng", "cellcode", "calloutcode"]
        let leaked = (pageWords + cellWords + calloutWords + afterTypeWords + afterLineStartWords).filter { excluded.contains($0) }
        let totalElapsed = CFAbsoluteTimeGetCurrent() - totalStart
        print(String(format: "cold-spell: total_grammar=%d excluded_leaked=%d total_time=%.2fs",
                     totalGrammar, leaked.count, totalElapsed))

        let ok = !pageWords.isEmpty
            && !cellWords.isEmpty
            && !calloutWords.isEmpty
            && !afterTypeWords.isEmpty
            && typedMarked
            && lineStartMarked
            && totalGrammar == 0
            && leaked.isEmpty
        print(ok ? "cold-spell: PASS" : "cold-spell: FAIL")
        return ok
    }

    /// What the standard settings held when the run began, to see at the end that the run left them alone.
    private static var standardSettings: [String: Any]?

    /// Item 2: comment markers and the trailing comments block stay completely hidden on the page in reading and
    /// Edit alike, stay invisible to Find/spelling/word count/headings, and keep the comments block last across edits.
    static func checkCommentsHidden() {
        let source = """
        # Heading <!--c:h1a2b3-->part<!--/c:h1a2b3--> title

        The build takes <!--c:7f3a-->about four minutes<!--/c:7f3a--> on a laptop.

        <!-- hashbrown:comments
        h1a2b3 · you · 2026-12-09 · Title note
        7f3a · you · 2026-12-09 · Is that with a cold cache?
        -->

        """
        func width(_ page: Page, _ needle: String) -> CGFloat {
            guard let layout = page.view.layoutManager, let container = page.view.textContainer else { return -1 }
            let range = (page.view.string as NSString).range(of: needle)
            guard range.location != NSNotFound else { return -1 }
            layout.ensureLayout(for: container)
            let next = layout.glyphIndexForCharacter(at: NSMaxRange(range))
            let end = layout.lineFragmentRect(forGlyphAt: next, effectiveRange: nil).minX + layout.location(forGlyphAt: next).x
            guard range.location > 0 else { return end - container.lineFragmentPadding }
            let previous = layout.glyphRange(forCharacterRange: NSRange(location: range.location - 1, length: 1), actualCharacterRange: nil)
            return end - layout.boundingRect(forGlyphRange: previous, in: container).maxX
        }

        let page = Page(source)
        expect(page.controller.widgets.liveViews.compactMap { $0 as? HTMLBlockView }.isEmpty,
               "the comments block is never drawn as an HTML widget",
               "\(page.controller.widgets.liveViews.count) widgets")

        // In Edit, moving the caret onto the commented words or right next to a marker never shows the marker.
        let openRange = (page.view.string as NSString).range(of: "<!--c:7f3a-->")
        let closeRange = (page.view.string as NSString).range(of: "<!--/c:7f3a-->")
        let wordsRange = (page.view.string as NSString).range(of: "about four minutes")
        page.view.setSelectedRange(NSRange(location: wordsRange.location + 2, length: 0))
        expect(width(page, "<!--c:7f3a-->") < 1 && width(page, "<!--/c:7f3a-->") < 1,
               "comment markers stay hidden with the caret inside commented words in Edit",
               "\(width(page, "<!--c:7f3a-->")), \(width(page, "<!--/c:7f3a-->"))")
        page.view.setSelectedRange(NSRange(location: openRange.location, length: 0))
        expect(width(page, "<!--c:7f3a-->") < 1,
               "comment opening marker stays hidden with the caret at it in Edit",
               "\(width(page, "<!--c:7f3a-->"))")
        page.view.setSelectedRange(NSRange(location: NSMaxRange(closeRange), length: 0))
        expect(width(page, "<!--/c:7f3a-->") < 1,
               "comment closing marker stays hidden with the caret right after it in Edit",
               "\(width(page, "<!--/c:7f3a-->"))")

        // Typing beside and inside commented words, then adding a paragraph at the end, preserves markers and keeps the comments block last.
        page.type("s", after: "laptop")
        page.type(" very", after: "about")
        page.pressReturn(after: "laptops.")
        page.type("Second paragraph.")
        let expected = """
        # Heading <!--c:h1a2b3-->part<!--/c:h1a2b3--> title

        The build takes <!--c:7f3a-->about very four minutes<!--/c:7f3a--> on a laptops.

        Second paragraph.

        <!-- hashbrown:comments
        h1a2b3 · you · 2026-12-09 · Title note
        7f3a · you · 2026-12-09 · Is that with a cold cache?
        -->

        """
        expectSaved(page, expected, "typing beside/inside commented words and adding a paragraph at the end keeps markers and the comments block last")

        // Backspace right after a closing marker deletes the visible character before it without breaking the marker.
        let bsPage = Page(source)
        let bsClose = (bsPage.view.string as NSString).range(of: "<!--/c:7f3a-->")
        bsPage.view.setSelectedRange(NSRange(location: NSMaxRange(bsClose), length: 0))
        bsPage.view.deleteBackward(nil)
        expectSaved(bsPage, source.replacingOccurrences(of: "minutes<!--/c:7f3a-->", with: "minute<!--/c:7f3a-->"),
                    "backspace right after a hidden closing marker edits visible text and keeps the marker intact")

        // Word count, Find, spelling, and heading anchor do not see comment markers or the comments block.
        let clean = Page(source)
        clean.controller.refreshStatsNow()
        expect(clean.controller.stats.words == 12, "word count ignores comment markers and the comments block", "\(clean.controller.stats.words)")
        clean.controller.query = "takes about four"
        clean.controller.refreshFind()
        let hitsWords = clean.controller.findCount
        clean.controller.query = "7f3a"
        clean.controller.refreshFind()
        let hitsID = clean.controller.findCount
        clean.controller.query = "hashbrown:comments"
        clean.controller.refreshFind()
        let hitsBlock = clean.controller.findCount
        expect(hitsWords == 1 && hitsID == 0 && hitsBlock == 0,
               "Find crosses comment markers and ignores marker IDs and the comments block",
               "\(hitsWords), \(hitsID), \(hitsBlock)")
        expect(clean.controller.headings.map(\.title) == ["Heading part title"] && LinkCheck.anchors(in: clean.controller.document) == ["heading-part-title"],
               "heading title and anchor ignore comment markers",
               "\(clean.controller.headings.map(\.title)) / \(LinkCheck.anchors(in: clean.controller.document))")
        let markerAt = (clean.view.string as NSString).range(of: "<!--c:7f3a-->")
        expect(clean.view.shouldSkipSpelling(in: markerAt), "spelling skips hidden comment markers")
    }

    /// Item 3: commented words carry a soft wash of the theme's colour, a small comment icon sits in the margin
    /// beside their first line with an accessibility label, and pointing at the icon strengthens the wash.
    static func checkCommentMarks() {
        let source = """
        The build takes <!--c:7f3a-->about four minutes<!--/c:7f3a--> on a laptop.

        <!-- hashbrown:comments
        7f3a · you · 2026-12-09 · Is that with a cold cache?
        -->

        """
        let page = Page(source)
        page.controller.setEditing(false)
        page.view.textContainerInset = NSSize(width: 64, height: 36)
        page.view.setFrameSize(NSSize(width: 900, height: 300))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)

        let wash = page.view.commentWashRects(for: "7f3a")
        let icon = page.view.commentIconRect(for: "7f3a")
        expect(!wash.isEmpty && wash[0].width > 40, "commented words have a wash rect on the page", "\(wash)")
        let colRight = page.view.textContainerOrigin.x + (page.view.textContainer?.size.width ?? 0)
        expect(icon != nil && icon!.minX >= colRight && abs(icon!.midY - (wash.first?.midY ?? -100)) < 12,
               "a small comment icon sits in the margin beside the commented words' first line",
               "icon=\(String(describing: icon)) colRight=\(colRight) wash=\(wash)")

        let resting = page.view.commentWashAlpha(for: "7f3a")
        page.view.setHoveredComment("7f3a")
        let hovered = page.view.commentWashAlpha(for: "7f3a")
        page.view.setHoveredComment(nil)
        expect(resting > 0 && hovered > resting,
               "pointing at the comment icon strengthens the wash on its words",
               "resting=\(resting) hovered=\(hovered)")

        let icons = (page.view.accessibilityChildren() ?? []).compactMap { $0 as? CommentIconElement }
        expect(icons.count == 1 && icons[0].accessibilityLabel()?.contains("about four minutes") == true && icons[0].accessibilityFrame().width > 0,
               "the margin comment icon exposes an accessibility label and real frame",
               "\(icons.map { ($0.accessibilityLabel() ?? "", $0.accessibilityFrame()) })")
        _ = window
    }

    /// Item 4: selecting words in a paragraph, heading, or list item enables Comment… (off in code/widgets/across
    /// blocks), adds the comment in reading and Edit alike with exact saved bytes, marks the document edited, and
    /// undoes in one step.
    static func checkCommentAdd() {
        let source = """
        # Build Notes

        Keep _underscore_ untouched.

        The build takes about four minutes on a laptop.

        - First list item
        - Second list item

        ```swift
        let build = 4
        ```

        """
        func windowed(_ markdown: String, editing: Bool) -> (Page, NSWindow, NSDocument, NSWindowController) {
            let page = Page(markdown)
            page.controller.setEditing(editing)
            let window = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = page.view
            let doc = NSDocument()
            let wc = NSWindowController(window: window)
            doc.addWindowController(wc)
            NSDocumentController.shared.addDocument(doc)
            window.makeFirstResponder(page.view)
            return (page, window, doc, wc)
        }
        func closeWindowed(_ window: NSWindow, _ doc: NSDocument, _ wc: NSWindowController) {
            doc.removeWindowController(wc)
            NSDocumentController.shared.removeDocument(doc)
            window.contentView = nil
            window.close()
        }
        var cal = Calendar(identifier: .gregorian)
        let utc = TimeZone(secondsFromGMT: 0)!
        cal.timeZone = utc
        let stamp = cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 7, minute: 31))!

        // Reading mode: select words, add a comment, verify exact bytes & dirty flag, undo in one step, redo.
        let (page, window, doc, wc) = windowed(source, editing: false)
        defer { closeWindowed(window, doc, wc) }
        let ns = page.view.string as NSString
        page.view.setSelectedRange(ns.range(of: "about four minutes"))
        expect(page.controller.canCommentSelection, "Comment… is enabled for selected words in reading mode")
        let rect = window.convertFromScreen(page.view.screenRect(forCharacter: page.view.selectedRange().location))
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: rect.midX, y: rect.midY), modifierFlags: [],
                                       timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        let first = page.view.menu(for: event)?.items.first
        expect(first?.title == "Comment…" && first?.keyEquivalent.lowercased() == "m" && first?.keyEquivalentModifierMask == [.command, .shift],
               "Comment… comes first in the selection menu with ⇧⌘M")
        let paletteRows = Palette(page: page.controller, workspace: .constant(Workspace()), start: .commands).rows
        expect(paletteRows.contains(where: { $0.id == "comment" && $0.key == "⇧⌘M" }),
               "the command palette offers Comment… (⇧⌘M) when words are selected")

        let addedID = page.controller.addComment(text: "Is that with a cold cache?", author: "tester", date: stamp, timeZone: utc, id: "7f3a1b")
        let expected = """
        # Build Notes

        Keep _underscore_ untouched.

        The build takes <!--c:7f3a1b-->about four minutes<!--/c:7f3a1b--> on a laptop.

        - First list item
        - Second list item

        ```swift
        let build = 4
        ```

        <!-- hashbrown:comments
        7f3a1b · tester · 2026-12-09 07:31 · Is that with a cold cache?
        -->

        """
        expect(addedID == "7f3a1b", "addComment returns the comment ID", "\(String(describing: addedID))")
        expectSaved(page, expected, "adding a comment in reading mode writes exact markers and block and leaves every other block untouched")
        expect(doc.isDocumentEdited, "adding a comment marks the window edited")

        // One Undo in reading mode restores the exact original bytes.
        _ = window.firstResponder?.tryToPerform(Selector(("undo:")), with: nil)
        expectSaved(page, source, "one Undo in reading mode restores the exact original bytes")
        _ = window.firstResponder?.tryToPerform(Selector(("redo:")), with: nil)
        expectSaved(page, expected, "and Redo in reading mode restores the comment")

        // Edit mode: heading and list item work; code block and cross-block selections are off.
        let (editPage, editWindow, editDoc, editWC) = windowed(source, editing: true)
        defer { closeWindowed(editWindow, editDoc, editWC) }
        let editNS = editPage.view.string as NSString
        editPage.view.setSelectedRange(editNS.range(of: "let build"))
        expect(!editPage.controller.canCommentSelection, "Comment… is off inside a code block")
        let crossStart = editNS.range(of: "laptop.").location
        let crossEnd = NSMaxRange(editNS.range(of: "First"))
        editPage.view.setSelectedRange(NSRange(location: crossStart, length: crossEnd - crossStart))
        expect(!editPage.controller.canCommentSelection, "Comment… is off when selection crosses blocks")
        let twoItemsStart = editNS.range(of: "First").location
        let twoItemsEnd = NSMaxRange(editNS.range(of: "Second"))
        editPage.view.setSelectedRange(NSRange(location: twoItemsStart, length: twoItemsEnd - twoItemsStart))
        expect(!editPage.controller.canCommentSelection, "Comment… is off when selection crosses list items")

        editPage.view.setSelectedRange(editNS.range(of: "Build"))
        expect(editPage.controller.canCommentSelection, "Comment… is on inside a heading in Edit")
        _ = editPage.controller.addComment(text: "Heading note", author: "tester", date: stamp, timeZone: utc, id: "aa1122")
        expect(editPage.saved.contains("# <!--c:aa1122-->Build<!--/c:aa1122--> Notes"),
               "commenting on a heading keeps the # prefix outside the marker", editPage.saved)
        _ = editWindow.firstResponder?.tryToPerform(Selector(("undo:")), with: nil)
        expectSaved(editPage, source, "one Undo in Edit restores the heading")

        let itemNS = editPage.view.string as NSString
        editPage.view.setSelectedRange(itemNS.range(of: "First list"))
        expect(editPage.controller.canCommentSelection, "Comment… is on inside one list item")
        _ = editPage.controller.addComment(text: "List note", author: "tester", date: stamp, timeZone: utc, id: "bb2233")
        expect(editPage.saved.contains("- <span></span><!--c:bb2233-->First list<!--/c:bb2233--> item"),
               "commenting on a list item keeps the list marker outside the shielded comment marker", editPage.saved)

        // Second comment in the same file appends to the existing comments block; one Undo removes only the second.
        let secondNS = editPage.view.string as NSString
        editPage.view.setSelectedRange(secondNS.range(of: "Build"))
        let firstOnly = editPage.saved
        _ = editPage.controller.addComment(text: "Second note", author: "tester", date: stamp, timeZone: utc, id: "cc3344")
        expect(editPage.saved.contains("bb2233 · tester · 2026-12-09 07:31 · List note\ncc3344 · tester · 2026-12-09 07:31 · Second note"),
               "a second comment appends to the existing comments block", editPage.saved)
        _ = editWindow.firstResponder?.tryToPerform(Selector(("undo:")), with: nil)
        expectSaved(editPage, firstOnly, "one Undo removes only the second comment")

        // Inline formatting: whole bold span puts markers outside; partial bold span puts markers inside.
        let (fmtPage, fmtWindow, fmtDoc, fmtWC) = windowed("This is **very fast** today.\n", editing: false)
        defer { closeWindowed(fmtWindow, fmtDoc, fmtWC) }
        fmtPage.view.setSelectedRange((fmtPage.view.string as NSString).range(of: "very fast"))
        _ = fmtPage.controller.addComment(text: "Whole bold", author: "tester", date: stamp, timeZone: utc, id: "dd4455")
        expect(fmtPage.saved.contains("This is <!--c:dd4455-->**very fast**<!--/c:dd4455--> today."),
               "commenting on a whole bold span keeps markers outside **", fmtPage.saved)
        _ = fmtWindow.firstResponder?.tryToPerform(Selector(("undo:")), with: nil)
        fmtPage.view.setSelectedRange((fmtPage.view.string as NSString).range(of: "fast"))
        _ = fmtPage.controller.addComment(text: "Partial bold", author: "tester", date: stamp, timeZone: utc, id: "ee5566")
        expect(fmtPage.saved.contains("This is **very <!--c:ee5566-->fast<!--/c:ee5566-->** today."),
               "commenting on part of a bold span keeps markers inside **", fmtPage.saved)

        // Disabled inside table cells, callouts, and raw HTML blocks.
        let (widPage, widWindow, widDoc, widWC) = windowed("| A | B |\n|---|---|\n| Cell | Two |\n\n> [!NOTE]\n> Callout body\n\n<div>Raw HTML</div>\n", editing: true)
        defer { closeWindowed(widWindow, widDoc, widWC) }
        widPage.view.setFrameSize(NSSize(width: 800, height: 600))
        widPage.view.layoutManager?.ensureLayout(for: widPage.view.textContainer!)
        if let bitmap = widPage.view.bitmapImageRepForCachingDisplay(in: widPage.view.bounds) { widPage.view.cacheDisplay(in: widPage.view.bounds, to: bitmap) }
        func fields(_ view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? fields($0) } }
        if let table = widPage.view.subviews.compactMap({ $0 as? TableBlockView }).first,
           let cell = fields(table).first(where: { $0.tag == 1000 }) {
            widWindow.makeFirstResponder(cell)
            expect(!widPage.controller.canCommentSelection, "Comment… is off inside a table cell")
        }
        widWindow.makeFirstResponder(widPage.view)
        widPage.view.setSelectedRange(NSRange(location: 0, length: (widPage.view.string as NSString).length))
        expect(!widPage.controller.canCommentSelection, "Comment… is off across widgets (table, callout, raw HTML)")

        // Composer input key behavior: Shift+Return inserts newline, Return submits, Escape cancels.
        var submitted = 0, cancelled = 0
        let input = CommentInputTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 60))
        input.onSubmit = { submitted += 1 }
        input.onCancel = { cancelled += 1 }
        input.string = "Line 1"
        input.setSelectedRange(NSRange(location: 6, length: 0))
        if let shiftRet = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
            input.keyDown(with: shiftRet)
        }
        input.insertText("Line 2", replacementRange: input.selectedRange())
        if let ret = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
            input.keyDown(with: ret)
        }
        if let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53) {
            input.keyDown(with: esc)
        }
        expect(input.string == "Line 1\nLine 2" && submitted == 1 && cancelled == 1,
               "composer input handles Shift+Return newline, Return submit, and Escape cancel",
               "text=\(input.string.debugDescription) submitted=\(submitted) cancelled=\(cancelled)")

        _ = (window, editWindow, fmtWindow, widWindow)
    }

    /// Item 5: reading, answering, and resolving comments through the same calls the popover makes,
    /// with author display ("You" for NSUserName()), hit-testing on washed words, and single-step Undo/Redo.
    static func checkCommentReplyAndResolve() {
        let original = """
        Keep _underscore_ untouched.

        The build takes <!--c:7f3a1b-->about four minutes<!--/c:7f3a1b--> on a laptop.

        <!-- hashbrown:comments
        7f3a1b · \(NSUserName()) · 2026-12-09 07:31 · Is that with a cold cache?
        -->

        """
        let page = Page(original)
        page.controller.setEditing(false)
        let window = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = page.view
        let doc = NSDocument()
        let wc = NSWindowController(window: window)
        doc.addWindowController(wc)
        NSDocumentController.shared.addDocument(doc)
        defer {
            doc.removeWindowController(wc)
            NSDocumentController.shared.removeDocument(doc)
            window.contentView = nil
            window.close()
        }
        window.makeFirstResponder(page.view)
        page.view.setFrameSize(NSSize(width: 900, height: 600))
        page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)

        // Author display: current user shows as "You"; other authors show verbatim.
        expect(PageController.displayAuthor(NSUserName()) == "You", "current account author displays as You",
               PageController.displayAuthor(NSUserName()))
        expect(PageController.displayAuthor("claude") == "claude", "other authors display verbatim",
               PageController.displayAuthor("claude"))

        // Clicking on washed words hit-tests to the comment ID.
        let wash = page.view.commentWashRects(for: "7f3a1b")
        let midPoint = wash.first.map { NSPoint(x: $0.midX, y: $0.midY) } ?? .zero
        expect(page.view.commentSpanHit(at: midPoint) == "7f3a1b",
               "a point inside commented words hit-tests to the comment ID",
               "\(String(describing: page.view.commentSpanHit(at: midPoint)))")

        var cal = Calendar(identifier: .gregorian)
        let utc = TimeZone(secondsFromGMT: 0)!
        cal.timeZone = utc
        let replyTime = cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 7, minute: 45))!

        // Answering appends a reply line, marks window edited, preserves untouched blocks, and is 1 Undo step.
        let replied = page.controller.replyToComment(id: "7f3a1b", text: "Yes, cold cache.\nWarm is 40s.", author: "claude", date: replyTime, timeZone: utc)
        let afterReply = """
        Keep _underscore_ untouched.

        The build takes <!--c:7f3a1b-->about four minutes<!--/c:7f3a1b--> on a laptop.

        <!-- hashbrown:comments
        7f3a1b · \(NSUserName()) · 2026-12-09 07:31 · Is that with a cold cache?
        7f3a1b · claude · 2026-12-09 07:45 · Yes, cold cache.\\nWarm is 40s.
        -->

        """
        expect(replied, "replyToComment succeeds for an existing ID")
        expectSaved(page, afterReply, "replying appends the escaped entry and leaves every other block untouched")
        expect(doc.isDocumentEdited, "replying marks the window edited")
        expect(page.controller.comment(id: "7f3a1b")?.entries.count == 2, "comment entries update after reply",
               "\(page.controller.comment(id: "7f3a1b")?.entries.count ?? 0)")

        // Unknown ID fails cleanly without changing bytes.
        expect(!page.controller.replyToComment(id: "nope00", text: "ignored", author: "claude", date: replyTime, timeZone: utc),
               "replyToComment returns false for an unknown ID")
        expectSaved(page, afterReply, "failed reply leaves bytes untouched")

        // Resolving removes markers, entries, and empty comments block; leaves every other block untouched.
        let resolved = page.controller.resolveComment(id: "7f3a1b")
        let afterResolve = """
        Keep _underscore_ untouched.

        The build takes about four minutes on a laptop.

        """
        expect(resolved, "resolveComment succeeds for an existing ID")
        expectSaved(page, afterResolve, "resolving removes markers, entries, and empty block while keeping other blocks untouched")
        expect(page.view.commentSpans.isEmpty, "resolving removes the wash and margin icon")

        // Undo once restores the thread with both entries; Undo again restores the original single entry; Redo walks back.
        _ = window.firstResponder?.tryToPerform(Selector(("undo:")), with: nil)
        expectSaved(page, afterReply, "one Undo after Resolve restores markers and full thread")
        expect(page.view.commentSpans.map(\.id) == ["7f3a1b"], "and restores the wash and margin icon")

        _ = window.firstResponder?.tryToPerform(Selector(("undo:")), with: nil)
        expectSaved(page, original, "second Undo restores the exact original bytes before the reply")

        _ = window.firstResponder?.tryToPerform(Selector(("redo:")), with: nil)
        expectSaved(page, afterReply, "Redo restores the reply")
        _ = window.firstResponder?.tryToPerform(Selector(("redo:")), with: nil)
        expectSaved(page, afterResolve, "second Redo resolves the comment again")
        _ = window
    }

    /// Item 6: Copy as Markdown, Copy Section as Markdown, plain Copy, and Export as Markdown Without Comments…
    /// never carry comment markers or the comments block.
    static func checkCommentsStripped() {
        let source = """
        # Build Notes

        Keep _underscore_ untouched.

        The build takes <!--c:7f3a1b-->about **four** minutes<!--/c:7f3a1b--> on a laptop.

        <!-- hashbrown:comments
        7f3a1b · tester · 2026-12-09 07:31 · Is that with a cold cache?
        -->

        """
        let clean = """
        # Build Notes

        Keep _underscore_ untouched.

        The build takes about **four** minutes on a laptop.

        """
        let page = Page(source)
        page.controller.setEditing(false)
        let ns = page.view.string as NSString

        // Copy as Markdown inside a paragraph strips comment markers while keeping Markdown formatting.
        let innerStart = ns.range(of: "takes ").location
        let innerEnd = NSMaxRange(ns.range(of: " on"))
        let inner = NSRange(location: innerStart, length: innerEnd - innerStart)
        page.view.setSelectedRange(inner)
        let copiedInline = page.controller.selectionMarkdown()
        expect(copiedInline == "takes about **four** minutes on",
               "Copy as Markdown inside a commented paragraph strips comment markers and keeps **bold**",
               copiedInline ?? "nil")

        // Copy as Markdown across multiple blocks strips markers and never includes the comments block.
        page.view.setSelectedRange(NSRange(location: 0, length: ns.length))
        let copiedAll = page.controller.selectionMarkdown()
        expect(copiedAll == clean.trimmingCharacters(in: .newlines),
               "Copy as Markdown across blocks strips markers and omits the comments block",
               copiedAll ?? "nil")

        // Copy Section as Markdown strips markers and omits the trailing comments block.
        let board = NSPasteboard.withUniqueName()
        if let headingID = page.controller.headings.first?.id {
            let copiedSection = page.controller.copyMarkdown(block: headingID, section: true, to: board)
            expect(copiedSection == clean && board.string(forType: .string) == clean,
                   "Copy Section as Markdown strips markers and omits the comments block",
                   copiedSection ?? "nil")
        } else {
            expect(false, "heading found for Copy Section as Markdown")
        }

        // Plain Copy (⌘C) strips hidden comment markers from the pasteboard.
        let plainBoard = NSPasteboard.withUniqueName()
        page.view.setSelectedRange(inner)
        _ = page.view.writeSelection(to: plainBoard, types: [.string])
        expect(plainBoard.string(forType: .string) == "takes about four minutes on",
               "plain Copy omits hidden comment markers",
               plainBoard.string(forType: .string) ?? "nil")

        // File → Export as Markdown Without Comments… writes exact clean bytes and preserves untouched blocks.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("hb-export-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let outURL = tmpDir.appendingPathComponent("clean.md")
        let exported = page.controller.exportMarkdownWithoutComments(to: outURL)
        let written = try? String(contentsOf: outURL, encoding: .utf8)
        expect(exported && written == clean,
               "Export as Markdown Without Comments… saves exact clean Markdown",
               "exported=\(exported) written=\(written ?? "nil")")
    }

    /// Review findings 1, 2, 5, 8, 9: arrow keys at hidden markers, byte-exact addComment inside
    /// styled/setext/*-list/hard-wrapped blocks, fast typing in a 1,500-paragraph file with comments,
    /// Edit-mode click on washed words not hijacking caret placement, and IME marked text in composer.
    static func checkCommentReviewFixes() {
        // Finding 1: arrow keys at hidden marker edges advance one visible character, never jumping to 0 or paragraph end.
        let arrowSource = "The build takes <!--c:7f3a-->about four minutes<!--/c:7f3a--> on a laptop.\n\n<!-- hashbrown:comments\n7f3a · tester · 2026-12-09 07:31 · Cold?\n-->\n"
        let arrowPage = Page(arrowSource)
        let arrowWin = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 800, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        arrowWin.isReleasedWhenClosed = false
        arrowWin.contentView = arrowPage.view
        arrowWin.makeFirstResponder(arrowPage.view)
        defer { arrowWin.contentView = nil; arrowWin.close() }
        arrowPage.view.layoutManager?.ensureLayout(for: arrowPage.view.textContainer!)
        let arrowNS = arrowPage.view.string as NSString
        let open = arrowNS.range(of: "<!--c:7f3a-->")
        let close = arrowNS.range(of: "<!--/c:7f3a-->")
        arrowPage.view.setSelectedRange(NSRange(location: open.location, length: 0))
        arrowPage.view.moveRight(nil)
        let rightFromOpen = arrowPage.view.selectedRange().location
        expect(rightFromOpen == NSMaxRange(open) + 1,
               "→ from before an opening comment marker moves one visible character forward (never to 0)",
               "got \(rightFromOpen), expected \(NSMaxRange(open) + 1)")
        arrowPage.view.setSelectedRange(NSRange(location: close.location, length: 0))
        arrowPage.view.moveRight(nil)
        let rightFromClose = arrowPage.view.selectedRange().location
        expect(rightFromClose == NSMaxRange(close) + 1,
               "→ from before a closing comment marker moves one visible character forward (never to 0)",
               "got \(rightFromClose), expected \(NSMaxRange(close) + 1)")
        arrowPage.view.setSelectedRange(NSRange(location: close.location, length: 0))
        arrowPage.view.moveLeft(nil)
        let leftFromClose = arrowPage.view.selectedRange().location
        expect(leftFromClose == close.location - 1,
               "← from before a closing comment marker moves one visible character back (never to paragraph end)",
               "got \(leftFromClose), expected \(close.location - 1)")
        // After addComment in Edit, pressing → and typing puts the letter right after the first commented letter, not at index 0.
        let addArrowPage = Page("The build takes about four minutes on a laptop.\n")
        let addArrowWin = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 800, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        addArrowWin.isReleasedWhenClosed = false
        addArrowWin.contentView = addArrowPage.view
        addArrowWin.makeFirstResponder(addArrowPage.view)
        defer { addArrowWin.contentView = nil; addArrowWin.close() }
        addArrowPage.view.setSelectedRange((addArrowPage.view.string as NSString).range(of: "about four minutes"))
        _ = addArrowPage.controller.addComment(text: "Note", author: "tester", id: "112233")
        addArrowPage.view.layoutManager?.ensureLayout(for: addArrowPage.view.textContainer!)
        addArrowPage.view.moveRight(nil)
        addArrowPage.type("Z")
        expect(!addArrowPage.saved.hasPrefix("Z") && addArrowPage.saved.contains("<!--c:112233-->aZbout four minutes<!--/c:112233-->"),
               "after Add Comment in Edit, → then typing inserts after the first commented letter, never at start of file",
               addArrowPage.saved)

        // Finding 2: addComment preserves untouched Markdown syntax inside the same block byte-for-byte.
        var cal = Calendar(identifier: .gregorian)
        let utc = TimeZone(secondsFromGMT: 0)!
        cal.timeZone = utc
        let stamp = cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 7, minute: 31))!
        let byteCases: [(name: String, md: String, needle: String)] = [
            ("hard-wrapped paragraph with _em_ and \\$5",
             "This paragraph is hard\nwrapped at _odd_ places and costs \\$5\nand ends with [a link](x.md).\n",
             "places and costs"),
            ("* list with __strong__ and continued line",
             "* Item with __strong__ words  \n  continued line\n* Second item\n",
             "Second"),
            ("setext heading",
             "Build Notes\n===========\n\nBody.\n",
             "Notes"),
        ]
        for tc in byteCases {
            let p = Page(tc.md)
            p.controller.setEditing(false)
            let range = (p.view.string as NSString).range(of: tc.needle)
            p.view.setSelectedRange(range)
            _ = p.controller.addComment(text: "Check", author: "tester", date: stamp, timeZone: utc, id: "abc123")
            let expected = MarkdownComments.add(in: tc.md, range: tc.md.range(of: tc.needle)!, text: "Check", author: "tester", date: stamp, timeZone: utc, id: "abc123").text
            expectSaved(p, expected, "addComment preserves byte-exact source in \(tc.name)")
        }

        // Finding 5: typing in a 1,500-paragraph file that has a comment stays fast (< 80 ms/keystroke).
        var longParts: [String] = ["The build takes <!--c:7f3a1b-->about four minutes<!--/c:7f3a1b--> on a laptop."]
        for i in 1..<1500 {
            longParts.append("Paragraph \(i) with ordinary words to measure typing speed in a long file.")
        }
        longParts.append("<!-- hashbrown:comments\n7f3a1b · tester · 2026-12-09 07:31 · Cold cache?\n-->")
        let longPage = Page(longParts.joined(separator: "\n\n") + "\n")
        longPage.view.setFrameSize(NSSize(width: 800, height: 600))
        longPage.view.layoutManager?.ensureLayout(for: longPage.view.textContainer!)
        var times: [Double] = []
        for round in 0..<3 {
            let t0 = CFAbsoluteTimeGetCurrent()
            longPage.type("X", after: "Paragraph \(700 + round) with")
            longPage.view.layoutManager?.ensureLayout(for: longPage.view.textContainer!)
            times.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
        }
        let quickest = times.min() ?? 999
        expect(quickest < 80, "typing in a 1,500-paragraph file with a comment stays fast",
               "keystrokes \(times.map { Int($0) }) ms")

        // Item 10: selection changes on an unrelated page do not scan another 300 KB page's storage, and
        // `commentableSelectionRange()` at the end of a 300 KB page stays O(1) instead of scanning every run.
        let bigBlock = """
        ```swift
        func sampleFn(arg: Int) -> String {
            let first = "alpha beta gamma delta epsilon"
            let second = "zeta eta theta iota kappa"
            return first + second
        }
        ```

        """
        let bigDoc = Page(String(repeating: bigBlock, count: 1_500) + "Final sentence here.\n")
        let bigEndRange = (bigDoc.view.string as NSString).range(of: "sentence")
        bigDoc.view.setSelectedRange(bigEndRange)
        let tRange0 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<5 { _ = bigDoc.controller.commentableSelectionRange() }
        let rangeMS = (CFAbsoluteTimeGetCurrent() - tRange0) * 1000 / 5
        expect(rangeMS < 5, "commentableSelectionRange at the end of a 300 KB page stays O(1)",
               String(format: "%.1f ms/call", rangeMS))
        let tOther0 = CFAbsoluteTimeGetCurrent()
        for _ in 0..<6 {
            let other = Page("Short page.\n")
            other.view.setSelectedRange(NSRange(location: 0, length: 5))
        }
        let otherMS = (CFAbsoluteTimeGetCurrent() - tOther0) * 1000
        expect(otherMS < 100, "selection notifications on unrelated pages do not re-scan a live 300 KB page",
               String(format: "%.1f ms for 6 pages", otherMS))
        _ = bigDoc

        // Finding 8: clicking washed words opens the thread in reading mode, not in Edit (where clicks place the caret).
        arrowPage.controller.setEditing(false)
        let readingOpens = arrowPage.view.shouldOpenCommentOnWashClick
        arrowPage.controller.setEditing(true)
        let editingOpens = arrowPage.view.shouldOpenCommentOnWashClick
        expect(readingOpens && !editingOpens,
               "clicking washed words opens the popover in reading mode only, not in Edit",
               "reading=\(readingOpens) edit=\(editingOpens)")

        // Finding 9: Return and Escape do not submit/cancel while IME marked text is active.
        var submitted = 0, cancelled = 0
        let input = CommentInputTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 60))
        input.onSubmit = { submitted += 1 }
        input.onCancel = { cancelled += 1 }
        input.setMarkedText("nihon", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        if let ret = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
            input.keyDown(with: ret)
        }
        if let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53) {
            input.keyDown(with: esc)
        }
        expect(submitted == 0 && cancelled == 0,
               "Return and Escape defer to IME while marked text is active",
               "submitted=\(submitted) cancelled=\(cancelled)")
    }

    /// Item 9: commenting at a paragraph's start, wrapped line's start, list item, or quote writes `<span></span>`
    /// straight before `<!--c:ID-->` (matching Core byte-for-byte), trims edge whitespace, hides the span+marker pair
    /// everywhere (layout, caret in Edit, arrows/backspace, Copy, Copy as Markdown, Export, Find, word count, spelling),
    /// removes the pair on Resolve, keeps bare line-start markers readable, and leaves unrelated user `<span></span>` alone.
    static func checkCommentLineStartShield() {
        var cal = Calendar(identifier: .gregorian)
        let utc = TimeZone(secondsFromGMT: 0)!
        cal.timeZone = utc
        let stamp = cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 9, minute: 30))!

        func markerDisplacement(_ page: Page, comparedTo clean: Page, marker: String, visible: String) -> (dx: CGFloat, allNull: Bool) {
            guard let layout = page.view.layoutManager, let container = page.view.textContainer,
                  let cleanLayout = clean.view.layoutManager, let cleanContainer = clean.view.textContainer else { return (-1, false) }
            let markerRange = (page.view.string as NSString).range(of: marker)
            let cleanVis = (clean.view.string as NSString).range(of: visible)
            guard markerRange.location != NSNotFound, cleanVis.location != NSNotFound else { return (-1, false) }
            layout.ensureLayout(for: container)
            cleanLayout.ensureLayout(for: cleanContainer)
            let glyphs = layout.glyphRange(forCharacterRange: markerRange, actualCharacterRange: nil)
            var checked = 0
            var allNull = true
            for g in glyphs.location..<NSMaxRange(glyphs) where NSLocationInRange(layout.characterIndexForGlyph(at: g), markerRange) {
                checked += 1
                let prop = layout.propertyForGlyph(at: g)
                let charIdx = layout.characterIndexForGlyph(at: g)
                let lineStartAnchor = prop.contains(.controlCharacter)
                    && charIdx > 0
                    && (page.view.string as NSString).character(at: charIdx - 1) == 10
                    && layout.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: container).width < 0.5
                if !prop.contains(.null) && !lineStartAnchor { allNull = false; break }
            }
            allNull = allNull && checked > 0
            let nextGlyph = layout.glyphIndexForCharacter(at: NSMaxRange(markerRange))
            let cleanGlyph = cleanLayout.glyphIndexForCharacter(at: cleanVis.location)
            let x = layout.lineFragmentRect(forGlyphAt: nextGlyph, effectiveRange: nil).minX + layout.location(forGlyphAt: nextGlyph).x
            let cleanX = cleanLayout.lineFragmentRect(forGlyphAt: cleanGlyph, effectiveRange: nil).minX + cleanLayout.location(forGlyphAt: cleanGlyph).x
            return (abs(x - cleanX), allNull)
        }

        let cases: [(name: String, md: String, visibleNeedle: String, rawNeedle: String, id: String)] = [
            ("paragraph start",
             "**The build** takes about *four* minutes\non a laptop.\n",
             "The build takes",
             "**The build** takes",
             "7f3a1b"),
            ("wrapped line start",
             "A wrapped paragraph that goes on\nand **here** the comment starts a line.\n",
             "and here the comment",
             "and **here** the comment",
             "bb2233"),
            ("list item",
             "- **Item** one of a list\n- Item two\n",
             "Item one",
             "**Item** one",
             "cc3344"),
            ("quote",
             "> **Quoted** words in a quote\n",
             "Quoted words",
             "**Quoted** words",
             "dd4455"),
        ]

        for tc in cases {
            let expected = MarkdownComments.add(in: tc.md, range: tc.md.range(of: tc.rawNeedle)!, text: "Note", author: "tester", date: stamp, timeZone: utc, id: tc.id).text
            let shieldMarker = "<span></span><!--c:\(tc.id)-->"
            expect(expected.contains(shieldMarker),
                   "Core add writes <span></span> before opening marker at \(tc.name)", expected)

            let page = Page(tc.md)
            page.controller.setEditing(false)
            let win = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            win.isReleasedWhenClosed = false
            win.contentView = page.view
            win.makeFirstResponder(page.view)
            defer { win.contentView = nil; win.close() }

            let sel = (page.view.string as NSString).range(of: tc.visibleNeedle)
            page.view.setSelectedRange(sel)
            _ = page.controller.addComment(text: "Note", author: "tester", date: stamp, timeZone: utc, id: tc.id)
            expectSaved(page, expected, "page addComment matches Core byte-for-byte at \(tc.name)")

            // Reload from written bytes: never drawn as HTML widget, zero width with caret at it in Edit, wash/icon present.
            let reloaded = Page(expected)
            reloaded.view.setFrameSize(NSSize(width: 900, height: 400))
            reloaded.view.layoutManager?.ensureLayout(for: reloaded.view.textContainer!)
            let cleanPage = Page(tc.md)
            cleanPage.view.setFrameSize(NSSize(width: 900, height: 400))
            cleanPage.view.layoutManager?.ensureLayout(for: cleanPage.view.textContainer!)
            expect(reloaded.controller.widgets.liveViews.compactMap { $0 as? HTMLBlockView }.isEmpty,
                   "shielded marker at \(tc.name) is never drawn as an HTML widget")
            let markerRange = (reloaded.view.string as NSString).range(of: shieldMarker)
            expect(markerRange.location != NSNotFound, "shielded marker stays intact in storage at \(tc.name)")
            if markerRange.location != NSNotFound {
                reloaded.view.setSelectedRange(NSRange(location: markerRange.location, length: 0))
                let disp = markerDisplacement(reloaded, comparedTo: cleanPage, marker: shieldMarker, visible: tc.visibleNeedle)
                expect(disp.allNull && disp.dx >= 0 && disp.dx < 1,
                       "shielded marker at \(tc.name) stays hidden with caret at it in Edit", "dx=\(disp.dx) allNull=\(disp.allNull)")
                expect(reloaded.view.shouldSkipSpelling(in: markerRange),
                       "spelling skips shielded marker at \(tc.name)")
            }
            expect(reloaded.view.commentSpans.map(\.id) == [tc.id],
                   "shielded marker produces an active comment span at \(tc.name)", "\(reloaded.view.commentSpans)")

            // Find, word count, plain Copy, Copy as Markdown, and Export all omit `<span></span>` and the markers.
            reloaded.controller.refreshStatsNow()
            cleanPage.controller.refreshStatsNow()
            expect(reloaded.controller.stats == cleanPage.controller.stats,
                   "word count ignores shielded marker at \(tc.name)",
                   "got \(reloaded.controller.stats) vs \(cleanPage.controller.stats)")
            reloaded.controller.query = "span"
            reloaded.controller.refreshFind()
            let spanHits = reloaded.controller.findCount
            reloaded.controller.query = tc.visibleNeedle
            reloaded.controller.refreshFind()
            let wordHits = reloaded.controller.findCount
            expect(spanHits == 0 && wordHits == 1,
                   "Find ignores <span></span> and matches visible words at \(tc.name)",
                   "spanHits=\(spanHits) wordHits=\(wordHits)")

            let allRange = NSRange(location: 0, length: (reloaded.view.string as NSString).length)
            reloaded.view.setSelectedRange(allRange)
            let copiedMD = reloaded.controller.selectionMarkdown() ?? ""
            expect(!copiedMD.contains("<span>") && !copiedMD.contains("<!--c:"),
                   "Copy as Markdown omits shielded marker at \(tc.name)", copiedMD)
            let pboard = NSPasteboard.withUniqueName()
            _ = reloaded.view.writeSelection(to: pboard, types: [.string])
            let copiedPlain = pboard.string(forType: .string) ?? ""
            expect(!copiedPlain.contains("<span>") && !copiedPlain.contains("<!--c:"),
                   "plain Copy omits shielded marker at \(tc.name)", copiedPlain)
            let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("hb-shield-exp-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: tmpDir) }
            let outURL = tmpDir.appendingPathComponent("clean.md")
            _ = reloaded.controller.exportMarkdownWithoutComments(to: outURL)
            expect((try? String(contentsOf: outURL, encoding: .utf8)) == tc.md,
                   "Export as Markdown Without Comments omits shielded marker at \(tc.name)")

            // Resolve takes the span with the markers, restoring exact original bytes.
            let resolved = page.controller.resolveComment(id: tc.id)
            expect(resolved, "resolveComment succeeds for shielded comment at \(tc.name)")
            expectSaved(page, tc.md, "Resolve removes <span></span> together with the markers at \(tc.name)")
        }

        // Selecting with leading/trailing whitespace or a trailing newline trims edges so closing markers never start a line.
        let trimSrc = "A wrapped paragraph that goes on\nand **here** the comment starts a line.\n"
        let trimPage = Page(trimSrc)
        trimPage.controller.setEditing(false)
        let trimNS = trimPage.view.string as NSString
        let withNewline = trimNS.range(of: "goes on\n")
        trimPage.view.setSelectedRange(withNewline)
        _ = trimPage.controller.addComment(text: "Trimmed", author: "tester", date: stamp, timeZone: utc, id: "aa1234")
        expect(trimPage.saved.contains("that <!--c:aa1234-->goes on<!--/c:aa1234-->\nand **here**"),
               "addComment trims trailing newline so closing marker never starts a line", trimPage.saved)

        let trimLeadPage = Page(trimSrc)
        trimLeadPage.controller.setEditing(false)
        trimLeadPage.view.setSelectedRange((trimLeadPage.view.string as NSString).range(of: "\nand here "))
        _ = trimLeadPage.controller.addComment(text: "Trim lead", author: "tester", date: stamp, timeZone: utc, id: "bb5678")
        expect(trimLeadPage.saved.contains("goes on\n<span></span><!--c:bb5678-->and **here**<!--/c:bb5678--> the"),
               "addComment trims leading newline and trailing space and shields the resulting line-start marker", trimLeadPage.saved)

        // Unrelated user `<span></span>` in the same file stays untouched on Add, Resolve, and Export.
        let userSpanMD = "Keep <span></span> here.\n\n**First** words.\n"
        let userSpanPage = Page(userSpanMD)
        userSpanPage.controller.setEditing(false)
        userSpanPage.view.setSelectedRange((userSpanPage.view.string as NSString).range(of: "First"))
        _ = userSpanPage.controller.addComment(text: "Keep user span", author: "tester", date: stamp, timeZone: utc, id: "cc9900")
        expect(userSpanPage.saved.contains("Keep <span></span> here.\n\n<span></span><!--c:cc9900-->**First**<!--/c:cc9900--> words.\n"),
               "unrelated user <span></span> stays intact when a shielded comment is added", userSpanPage.saved)
        _ = userSpanPage.controller.resolveComment(id: "cc9900")
        expectSaved(userSpanPage, userSpanMD, "Resolve removes only the comment's own <span></span> and leaves user <span></span> intact")

        // Bare marker at a line's start WITHOUT `<span></span>` (hand-written or morning's build) is still read,
        // hidden on the page, and resolved cleanly.
        let bare = "<!--c:old123-->**The build** takes<!--/c:old123--> about four minutes.\n\n<!-- hashbrown:comments\nold123 · tester · 2026-12-09 · Legacy\n-->\n"
        let barePage = Page(bare)
        expect(barePage.controller.widgets.liveViews.compactMap { $0 as? HTMLBlockView }.isEmpty
               && barePage.view.commentSpans.map(\.id) == ["old123"],
               "bare line-start marker without <span></span> is still read and washed on the page")
        expect(barePage.controller.resolveComment(id: "old123"), "bare line-start marker still resolves")
        expectSaved(barePage, "**The build** takes about four minutes.\n", "resolving a bare line-start marker restores clean Markdown")

        // Arrow keys and Backspace around a shielded marker at paragraph start stay on visible characters.
        let arrowShield = Page(MarkdownComments.add(in: "**The build** takes four minutes.\n", range: "**The build** takes four minutes.\n".range(of: "**The build**")!, text: "Start", author: "tester", date: stamp, timeZone: utc, id: "ee1122").text)
        let arrowWin = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 800, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        arrowWin.isReleasedWhenClosed = false
        arrowWin.contentView = arrowShield.view
        arrowWin.makeFirstResponder(arrowShield.view)
        defer { arrowWin.contentView = nil; arrowWin.close() }
        arrowShield.view.layoutManager?.ensureLayout(for: arrowShield.view.textContainer!)
        let shieldStr = "<span></span><!--c:ee1122-->"
        let openRange = (arrowShield.view.string as NSString).range(of: shieldStr)
        arrowShield.view.setSelectedRange(NSRange(location: NSMaxRange(openRange), length: 0))
        arrowShield.view.moveLeft(nil)
        expect(arrowShield.view.selectedRange().location == NSMaxRange(openRange),
               "← at the first visible letter after a document-start shielded marker does not step behind the hidden marker",
               "got \(arrowShield.view.selectedRange().location), expected \(NSMaxRange(openRange))")
        arrowShield.view.deleteBackward(nil)
        expect(arrowShield.view.string.hasPrefix(shieldStr + "The build"),
               "Backspace at the first visible letter after a document-start shielded marker leaves the marker intact",
               arrowShield.view.string)

        // Quote bar beside a quote that opens with a shielded marker stays on the quote line (never bleeds into the previous block).
        let listThenQuote = "- Item two\n\n> <span></span><!--c:dd4455-->**Quoted** words<!--/c:dd4455--> in a quote\n\n<!-- hashbrown:comments\ndd4455 · tester · 2026-12-09 09:30 · Check quote\n-->\n"
        let lqPage = Page(listThenQuote)
        lqPage.view.setFrameSize(NSSize(width: 900, height: 400))
        lqPage.view.layoutManager?.ensureLayout(for: lqPage.view.textContainer!)
        let bars = lqPage.view.quoteBars(in: NSRange(location: 0, length: (lqPage.view.string as NSString).length))
        let wash = lqPage.view.commentWashRects(for: "dd4455")
        expect(bars.count == 1 && !wash.isEmpty && abs(bars[0].minY - wash[0].minY) < 4 && bars[0].height < wash[0].height + 10,
               "quote bar beside a line-start shielded comment stays on the quote line and never bleeds into the block above",
               "bars=\(bars) wash=\(wash)")

        // Review finding 1: selecting a paragraph whose first words already carry a line-start comment (e.g. triple-click),
        // adding a second comment, and resolving the outer comment leaves a single `<span></span>`, keeps the inner comment
        // on the page (not an HTML block), and still lets the inner comment resolve cleanly.
        let nestedSrc = "<span></span><!--c:aa0001-->**The build**<!--/c:aa0001--> takes about four minutes.\n\nNext paragraph.\n\n<!-- hashbrown:comments\naa0001 · tester · 2026-12-09 09:30 · First\n-->\n"
        let nestedPage = Page(nestedSrc)
        nestedPage.controller.setEditing(false)
        let firstParaEnd = (nestedPage.view.string as NSString).range(of: "minutes.").location + 8
        nestedPage.view.setSelectedRange(NSRange(location: 0, length: firstParaEnd))
        let outerID = nestedPage.controller.addComment(text: "Whole paragraph", author: "tester", date: stamp, timeZone: utc, id: "bb0002")
        expect(outerID == "bb0002", "adding a second comment over an already-commented line start succeeds")
        nestedPage.view.setHoveredComment("aa0001")
        expect(nestedPage.controller.resolveComment(id: "bb0002"), "resolving the outer line-start comment succeeds")
        expect(nestedPage.view.hoveredCommentID == nil, "resolving a comment drops the old hover position")
        expect(!nestedPage.saved.contains("<span></span><span></span>")
               && nestedPage.saved.hasPrefix("<span></span><!--c:aa0001-->**The build**<!--/c:aa0001--> takes about four minutes."),
               "resolving the outer line-start comment leaves exactly one <span></span> before the inner comment",
               nestedPage.saved)
        let innerComments = MarkdownComments.comments(in: nestedPage.saved)
        expect(nestedPage.controller.widgets.liveViews.compactMap { $0 as? HTMLBlockView }.isEmpty
               && nestedPage.view.commentSpans.map(\.id) == ["aa0001"]
               && innerComments.first?.words == "The build",
               "inner line-start comment stays rendered as prose and active after outer resolve",
               "widgets=\(nestedPage.controller.widgets.liveViews.count) spans=\(nestedPage.view.commentSpans.map(\.id)) comments=\(innerComments)")
        expect(nestedPage.controller.resolveComment(id: "aa0001"), "inner line-start comment still resolves after outer resolve")
        expectSaved(nestedPage, "**The build** takes about four minutes.\n\nNext paragraph.\n",
                    "resolving the surviving inner line-start comment restores clean Markdown")

        // Review finding 2: deleting words before a closing marker on a wrapped line (or after splitting a paragraph)
        // shields the resulting line-start closing marker with `<span></span>` so GitHub still parses the line.
        let wrapCloseSrc = "A paragraph that is hard\nwrapped at <!--c:a1-->odd\nplaces<!--/c:a1--> with **bold** text.\n\n<!-- hashbrown:comments\na1 · tester · 2026-12-09 09:30 · Wrap\n-->\n"
        let wrapClosePage = Page(wrapCloseSrc)
        wrapClosePage.controller.setEditing(true)
        let placesRange = (wrapClosePage.view.string as NSString).range(of: "places")
        wrapClosePage.view.setSelectedRange(placesRange)
        wrapClosePage.view.deleteBackward(nil)
        expect(wrapClosePage.saved.contains("wrapped at <!--c:a1-->odd\n<span></span><!--/c:a1--> with **bold** text."),
               "deleting words before a closing marker on a wrapped line shields the line-start closing marker",
               wrapClosePage.saved)
        let wrapCloseReload = Page(wrapClosePage.saved)
        expect(wrapCloseReload.controller.widgets.liveViews.compactMap { $0 as? HTMLBlockView }.isEmpty,
               "shielded closing marker on a wrapped line is not drawn as an HTML block")
        wrapCloseReload.view.setSelectedRange(NSRange(location: 0, length: (wrapCloseReload.view.string as NSString).length))
        let wrapClosePB = NSPasteboard.withUniqueName()
        _ = wrapCloseReload.view.writeSelection(to: wrapClosePB, types: [.string])
        expect(!(wrapClosePB.string(forType: .string) ?? "").contains("<span>"),
               "plain Copy omits shielded closing marker", wrapClosePB.string(forType: .string) ?? "")
        expect(wrapCloseReload.controller.resolveComment(id: "a1"), "shielded closing marker resolves cleanly")
        expectSaved(wrapCloseReload, "A paragraph that is hard\nwrapped at odd\n with **bold** text.\n",
                    "resolving a shielded closing marker removes <span></span> with it")

        let splitCloseSrc = "<span></span><!--c:a1-->The build takes about four minutes<!--/c:a1--> on a **laptop** today.\n\n<!-- hashbrown:comments\na1 · tester · 2026-12-09 09:30 · Split\n-->\n"
        let splitClosePage = Page(splitCloseSrc)
        splitClosePage.controller.setEditing(true)
        let afterFour = (splitClosePage.view.string as NSString).range(of: "four").location + 4
        splitClosePage.view.setSelectedRange(NSRange(location: afterFour, length: 0))
        splitClosePage.view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let minutesRange = (splitClosePage.view.string as NSString).range(of: " minutes")
        splitClosePage.view.setSelectedRange(minutesRange)
        splitClosePage.view.deleteBackward(nil)
        expect(splitClosePage.saved.contains("\n\n<span></span><!--/c:a1--> on a **laptop** today."),
               "splitting a commented paragraph and deleting text before its closing marker shields the paragraph-start closing marker",
               splitClosePage.saved)
        let splitCloseReload = Page(splitClosePage.saved)
        expect(splitCloseReload.controller.widgets.liveViews.compactMap { $0 as? HTMLBlockView }.isEmpty,
               "paragraph-start shielded closing marker is not drawn as an HTML block")
        expect(splitCloseReload.controller.resolveComment(id: "a1"), "paragraph-start shielded closing marker resolves cleanly")
        expect(!splitCloseReload.saved.contains("<span></span>") && !splitCloseReload.saved.contains("<!--/c:a1-->"),
               "resolving a paragraph-start shielded closing marker removes both markers and spans",
               splitCloseReload.saved)

        // Review finding 3: commenting on the opening words of a footnote definition writes `<span></span>` straight
        // after `[^label]: `, matching Core byte-for-byte, and triple-clicking a footnote trims its label cleanly.
        let footnoteMD = "Text[^1].\n\n[^1]: Footnote **text** here and more.\n"
        let footnoteCore = MarkdownComments.add(
            in: footnoteMD,
            range: footnoteMD.range(of: "Footnote **text** here")!,
            text: "Check footnote",
            author: "tester",
            date: stamp,
            timeZone: utc,
            id: "f1f1f1"
        ).text
        let footnotePage = Page(footnoteMD)
        footnotePage.controller.setEditing(false)
        footnotePage.view.setSelectedRange((footnotePage.view.string as NSString).range(of: "Footnote text here"))
        _ = footnotePage.controller.addComment(text: "Check footnote", author: "tester", date: stamp, timeZone: utc, id: "f1f1f1")
        expect(footnotePage.saved == footnoteCore
               && footnotePage.saved.contains("[^1]: <span></span><!--c:f1f1f1-->Footnote **text** here<!--/c:f1f1f1--> and more."),
               "commenting on a footnote's opening words writes <span></span> after [^1]: matching Core byte-for-byte",
               footnotePage.saved)
        expect(footnotePage.controller.resolveComment(id: "f1f1f1"), "resolving a footnote line-start comment succeeds")
        expectSaved(footnotePage, footnoteMD, "resolving a footnote line-start comment restores exact original bytes")

        let footnoteTriple = Page(footnoteMD)
        footnoteTriple.controller.setEditing(false)
        let fnLineRange = (footnoteTriple.view.string as NSString).range(of: "1 Footnote text here and more.")
        footnoteTriple.view.setSelectedRange(fnLineRange)
        _ = footnoteTriple.controller.addComment(text: "Whole footnote", author: "tester", date: stamp, timeZone: utc, id: "f2f2f2")
        expect(footnoteTriple.saved.contains("[^1]: <span></span><!--c:f2f2f2-->Footnote **text** here and more.<!--/c:f2f2f2-->"),
               "selecting a whole footnote definition trims the [^1]: label and shields the opening marker",
               footnoteTriple.saved)
    }

    /// Item 11: clicking a margin comment icon with real mouse-down and mouse-up events through the window opens
    /// its thread popover in both reading and Edit modes (including at narrow widths), leaves the caret untouched
    /// in Edit, toggles closed on a second click, and exposes an enabled accessibility button with a press action.
    static func checkCommentIconClick() {
        let sample = """
        # Build notes

        The build takes <!--c:7f3a-->about four minutes<!--/c:7f3a--> on a laptop. Most of that is the first compile; the
        second run is much faster because nothing has to be fetched again.

        <!--c:b2c4-->Releases go out on Fridays<!--/c:b2c4--> unless a check fails. The person on call that week signs
        the build and writes the notes.

        <!-- hashbrown:comments
        7f3a · agents · 2026-12-09 07:31 · Is that with a cold cache?
        7f3a · codex · 2026-12-09 07:40 · Yes. Warm it is about forty seconds.
        b2c4 · agents · 2026-12-09 08:02 · Fridays even before a holiday?
        -->
        """
        func texts(in view: NSView?) -> [HBTextView] {
            guard let view else { return [] }
            return ((view as? HBTextView).map { [$0] } ?? []) + view.subviews.flatMap { texts(in: $0) }
        }
        let hosting = NSHostingView(rootView: DocumentView(document: .constant(HashbrownDocument(text: sample)), fileURL: nil))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 900, height: 700),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer {
            texts(in: hosting).first?.page?.closeCommentPopover()
            window.contentView = nil
            window.toolbar = nil
            window.close()
        }
        let deadline = Date().addingTimeInterval(5)
        repeat {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            window.layoutIfNeeded()
        } while (texts(in: hosting).first?.commentSpans.count ?? 0) < 2 && Date() < deadline

        guard let text = texts(in: hosting).first, let page = text.page else {
            expect(false, "document window opens with page for comment icon click check")
            return
        }
        text.layoutManager?.ensureLayout(for: text.textContainer!)

        func sendMouseClick(at viewPoint: NSPoint, releaseAt releaseViewPoint: NSPoint? = nil) {
            let downWin = text.convert(viewPoint, to: nil)
            let upWin = text.convert(releaseViewPoint ?? viewPoint, to: nil)
            let t = ProcessInfo.processInfo.systemUptime
            guard let target = window.contentView?.superview?.hitTest(downWin) else { return }
            if let down = NSEvent.mouseEvent(with: .leftMouseDown, location: downWin, modifierFlags: [], timestamp: t, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) {
                target.mouseDown(with: down)
            }
            if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: upWin, modifierFlags: [], timestamp: t + 0.02, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0) {
                target.mouseUp(with: up)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        func threadOpen(for id: String) -> Bool {
            page.activeCommentID == id && (page.activeCommentPopover?.contentViewController as? CommentThreadViewController) != nil
        }

        // 1. Accessibility elements: enabled buttons with a working press action (and disabled once resolved).
        let icons = (text.accessibilityChildren() ?? []).compactMap { $0 as? CommentIconElement }
        expect(icons.count == 2, "both margin comment icons appear as accessibility children", "count=\(icons.count)")
        let pressSel = #selector(NSAccessibilityProtocol.accessibilityPerformPress)
        let overridesPress = CommentIconElement.instanceMethod(for: pressSel) != NSAccessibilityElement.instanceMethod(for: pressSel)
        for icon in icons {
            let hasPress = icon.isAccessibilitySelectorAllowed(pressSel) && overridesPress
            expect(icon.accessibilityRole() == .button && icon.isAccessibilityEnabled() && hasPress,
                   "margin comment icon \(icon.commentID) is an enabled accessibility button with a press action",
                   "role=\(String(describing: icon.accessibilityRole())) enabled=\(icon.isAccessibilityEnabled()) hasPress=\(hasPress)")
        }
        if let firstIcon = icons.first(where: { $0.commentID == "7f3a" }) {
            let pressed = firstIcon.accessibilityPerformPress()
            expect(pressed && threadOpen(for: "7f3a"),
                   "pressing the margin comment icon accessibility element opens its thread",
                   "pressed=\(pressed) active=\(String(describing: page.activeCommentID)) hasPopover=\(page.activeCommentPopover != nil)")
            page.closeCommentPopover()
        }

        // 2. Reading mode: mouse-down + mouse-up on each icon through window.sendEvent opens its thread, and
        // clicking the open icon again closes it; pressing and dragging away leaves it closed.
        page.setEditing(false)
        text.layoutManager?.ensureLayout(for: text.textContainer!)
        guard let icon1 = text.commentIconRect(for: "7f3a"),
              let icon2 = text.commentIconRect(for: "b2c4") else {
            expect(false, "both margin comment icon rects exist")
            return
        }
        sendMouseClick(at: NSPoint(x: icon1.midX, y: icon1.midY))
        expect(threadOpen(for: "7f3a"),
               "mouse click on first comment icon opens its thread in reading mode",
               "active=\(String(describing: page.activeCommentID)) hasPopover=\(page.activeCommentPopover != nil)")

        sendMouseClick(at: NSPoint(x: icon2.midX, y: icon2.midY))
        expect(threadOpen(for: "b2c4"),
               "mouse click on second comment icon switches to its thread in reading mode",
               "active=\(String(describing: page.activeCommentID)) hasPopover=\(page.activeCommentPopover != nil)")

        sendMouseClick(at: NSPoint(x: icon2.midX, y: icon2.midY))
        expect(page.activeCommentID == nil && page.activeCommentPopover == nil,
               "clicking an open comment icon again closes its thread",
               "active=\(String(describing: page.activeCommentID)) hasPopover=\(page.activeCommentPopover != nil)")

        sendMouseClick(at: NSPoint(x: icon1.midX, y: icon1.midY), releaseAt: NSPoint(x: 40, y: 40))
        expect(page.activeCommentID == nil && page.activeCommentPopover == nil,
               "pressing a comment icon and releasing away from it leaves the thread closed",
               "active=\(String(describing: page.activeCommentID))")

        // 3. Edit mode: mouse click on the icon opens its thread and keeps the caret where it was.
        page.setEditing(true)
        text.layoutManager?.ensureLayout(for: text.textContainer!)
        let caretAt = (text.string as NSString).range(of: "four minutes").location
        text.setSelectedRange(NSRange(location: caretAt, length: 0))
        let editIcon1 = text.commentIconRect(for: "7f3a")!
        sendMouseClick(at: NSPoint(x: editIcon1.midX, y: editIcon1.midY))
        expect(threadOpen(for: "7f3a"),
               "mouse click on comment icon opens its thread in Edit mode",
               "active=\(String(describing: page.activeCommentID)) hasPopover=\(page.activeCommentPopover != nil)")
        expect(text.selectedRange() == NSRange(location: caretAt, length: 0),
               "clicking a comment icon in Edit does not move the text caret",
               "got=\(text.selectedRange()) expected={\(caretAt), 0}")
        page.closeCommentPopover()

        // 4. Narrow window (443 pt, matching the screen check's minimum width): icon click still opens the thread.
        page.setEditing(false)
        window.setContentSize(NSSize(width: 443, height: 700))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        window.layoutIfNeeded()
        text.layoutManager?.ensureLayout(for: text.textContainer!)
        if let narrowIcon = text.commentIconRect(for: "7f3a") {
            sendMouseClick(at: NSPoint(x: narrowIcon.midX, y: narrowIcon.midY))
            expect(threadOpen(for: "7f3a"),
                   "mouse click on comment icon opens its thread at narrow window width",
                   "active=\(String(describing: page.activeCommentID)) hasPopover=\(page.activeCommentPopover != nil)")
            page.closeCommentPopover()
        } else {
            expect(false, "margin comment icon rect exists at narrow window width")
        }

        // 5. Double-clicking a comment icon (clickCount 1 then 2) leaves the thread open rather than flashing shut,
        // both when the popover stayed open and when a transient dismissal closed it on the second mouse-down.
        page.closeCommentPopover()
        page.setEditing(false)
        window.setContentSize(NSSize(width: 900, height: 700))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        window.layoutIfNeeded()
        text.layoutManager?.ensureLayout(for: text.textContainer!)
        func sendMouseClickCount(_ count: Int, at viewPoint: NSPoint, eventNumber: Int) {
            let winPt = text.convert(viewPoint, to: nil)
            let t = ProcessInfo.processInfo.systemUptime
            guard let target = window.contentView?.superview?.hitTest(winPt) else { return }
            if let down = NSEvent.mouseEvent(with: .leftMouseDown, location: winPt, modifierFlags: [], timestamp: t, windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: count, pressure: 1) {
                target.mouseDown(with: down)
            }
            if let up = NSEvent.mouseEvent(with: .leftMouseUp, location: winPt, modifierFlags: [], timestamp: t + 0.02, windowNumber: window.windowNumber, context: nil, eventNumber: eventNumber, clickCount: count, pressure: 0) {
                target.mouseUp(with: up)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        if let dblIcon = text.commentIconRect(for: "7f3a") {
            let pt = NSPoint(x: dblIcon.midX, y: dblIcon.midY)
            sendMouseClickCount(1, at: pt, eventNumber: 10)
            sendMouseClickCount(2, at: pt, eventNumber: 11)
            expect(threadOpen(for: "7f3a"),
                   "double-clicking a comment icon leaves its thread open",
                   "active=\(String(describing: page.activeCommentID)) hasPopover=\(page.activeCommentPopover != nil)")

            // Simulate `.transient` auto-closing on the second mouse-down of a double-click: must reopen on mouse-up.
            page.closeCommentPopover()
            page.transientClosedComment = (id: "7f3a", eventNumber: 12)
            sendMouseClickCount(2, at: pt, eventNumber: 12)
            expect(threadOpen(for: "7f3a"),
                   "second click of a double-click reopens the thread after a transient dismissal",
                   "active=\(String(describing: page.activeCommentID)) hasPopover=\(page.activeCommentPopover != nil)")
            page.closeCommentPopover()
        }

        // 6. Stale accessibility element reports disabled once its comment is resolved.
        if let secondIcon = icons.first(where: { $0.commentID == "b2c4" }) {
            _ = page.resolveComment(id: "b2c4")
            expect(!secondIcon.isAccessibilityEnabled() && !secondIcon.accessibilityPerformPress(),
                   "a resolved comment icon's stale accessibility element reports disabled and refuses press",
                   "enabled=\(secondIcon.isAccessibilityEnabled())")
        }
    }

    /// Item 12: a commented paragraph (whether the comment starts the paragraph or sits in the middle, bare or
    /// shielded with `<span></span>`) sits at the exact same vertical and horizontal place as the same paragraph
    /// without the comment, and keeps its gap across Resolve and Undo.
    static func checkCommentParagraphSpacing() {
        func position(of needle: String, in page: Page) -> NSPoint? {
            guard let layout = page.view.layoutManager, let container = page.view.textContainer else { return nil }
            layout.ensureLayout(for: container)
            let range = (page.view.string as NSString).range(of: needle)
            guard range.location != NSNotFound else { return nil }
            let glyph = layout.glyphIndexForCharacter(at: range.location)
            let used = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let loc = layout.location(forGlyphAt: glyph)
            return NSPoint(x: used.minX + loc.x, y: used.minY)
        }
        func makePage(_ markdown: String) -> Page {
            let page = Page(markdown)
            page.controller.setEditing(false)
            page.view.textContainerInset = NSSize(width: 64, height: 36)
            page.view.setFrameSize(NSSize(width: 900, height: 800))
            page.view.layoutManager?.ensureLayout(for: page.view.textContainer!)
            return page
        }

        let sample = """
        # Build notes

        The build takes <!--c:7f3a-->about four minutes<!--/c:7f3a--> on a laptop. Most of that is the first compile; the
        second run is much faster because nothing has to be fetched again.

        <!--c:b2c4-->Releases go out on Fridays<!--/c:b2c4--> unless a check fails. The person on call that week signs
        the build and writes the notes.

        ## Steps

        - Run the checks before anything else.

        <!-- hashbrown:comments
        7f3a · agents · 2026-12-09 07:31 · Is that with a cold cache?
        7f3a · codex · 2026-12-09 07:40 · Yes. Warm it is about forty seconds.
        b2c4 · agents · 2026-12-09 08:02 · Fridays even before a holiday?
        -->
        """
        let cleanSample = MarkdownComments.strippingComments(from: sample)
        let shieldedSample = sample.replacingOccurrences(of: "<!--c:b2c4-->", with: "<span></span><!--c:b2c4-->")

        let cleanPage = makePage(cleanSample)
        let barePage = makePage(sample)
        let shieldedPage = makePage(shieldedSample)

        for (label, p) in [("bare sample", barePage), ("shielded sample", shieldedPage)] {
            for needle in ["The build takes", "Releases go out", "Steps"] {
                let got = position(of: needle, in: p)
                let want = position(of: needle, in: cleanPage)
                let ok = got != nil && want != nil && abs(got!.y - want!.y) < 0.5 && abs(got!.x - want!.x) < 0.5
                expect(ok,
                       "\(label) places “\(needle)” at the same position as without comments",
                       "got=\(String(describing: got)) clean=\(String(describing: want))")
            }
            if let layout = p.view.layoutManager {
                let marker = label == "bare sample" ? "<!--c:b2c4-->" : "<span></span><!--c:b2c4-->"
                let mr = (p.view.string as NSString).range(of: marker)
                let g0 = layout.glyphIndexForCharacter(at: mr.location)
                expect(layout.notShownAttribute(forGlyphAt: g0),
                       "\(label) line-start marker anchor glyph is marked not-shown",
                       "prop=\(layout.propertyForGlyph(at: g0)) notShown=\(layout.notShownAttribute(forGlyphAt: g0))")
            }
        }

        // Resolve and Undo must keep the second paragraph at the exact same y coordinate (no jump).
        let beforeResolve = position(of: "Releases go out", in: barePage)
        let win = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 900, height: 800), styleMask: [.titled], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.contentView = barePage.view
        defer { win.contentView = nil; win.close() }
        _ = barePage.controller.resolveComment(id: "b2c4")
        let afterResolve = position(of: "Releases go out", in: barePage)
        barePage.view.undoManager?.undo()
        let afterUndo = position(of: "Releases go out", in: barePage)
        expect(beforeResolve != nil && afterResolve != nil && afterUndo != nil
               && abs(beforeResolve!.y - afterResolve!.y) < 0.5
               && abs(beforeResolve!.y - afterUndo!.y) < 0.5,
               "resolving and undoing a paragraph-start comment keeps the paragraph at the same y coordinate",
               "before=\(String(describing: beforeResolve)) resolve=\(String(describing: afterResolve)) undo=\(String(describing: afterUndo))")

        // Additional block transitions: paragraph after heading, heading after paragraph, wrapped line, quote, mid-paragraph.
        let extraCases: [(name: String, md: String, needle: String)] = [
            ("paragraph starting with comment under heading",
             "# Heading\n\n<span></span><!--c:a1-->First paragraph<!--/c:a1--> here.\n\n<!-- hashbrown:comments\na1 · u · 2026-12-09 · hi\n-->\n",
             "First paragraph"),
            ("heading starting with comment under paragraph",
             "First paragraph.\n\n## <!--c:a1-->Second heading<!--/c:a1-->\n\nAfter.\n\n<!-- hashbrown:comments\na1 · u · 2026-12-09 · hi\n-->\n",
             "Second heading"),
            ("wrapped second line starting with comment",
             "Line one\n<span></span><!--c:a1-->Line two<!--/c:a1-->\n\nNext.\n\n<!-- hashbrown:comments\na1 · u · 2026-12-09 · hi\n-->\n",
             "Line two"),
            ("quote starting with comment under paragraph",
             "First paragraph.\n\n> <span></span><!--c:a1-->Quoted<!--/c:a1--> words.\n\n<!-- hashbrown:comments\na1 · u · 2026-12-09 · hi\n-->\n",
             "Quoted"),
            ("mid-paragraph comment under paragraph",
             "First paragraph.\n\nSecond <!--c:a1-->paragraph<!--/c:a1--> here.\n\n<!-- hashbrown:comments\na1 · u · 2026-12-09 · hi\n-->\n",
             "Second"),
        ]
        for tc in extraCases {
            let commented = makePage(tc.md)
            let clean = makePage(MarkdownComments.strippingComments(from: tc.md))
            let got = position(of: tc.needle, in: commented)
            let want = position(of: tc.needle, in: clean)
            let ok = got != nil && want != nil && abs(got!.y - want!.y) < 0.5 && abs(got!.x - want!.x) < 0.5
            expect(ok,
                   "\(tc.name) stays at the same position as without comments",
                   "got=\(String(describing: got)) clean=\(String(describing: want))")
        }

        // Review finding 1: ⌘←, ⌃A, and ⇧⌘← on a paragraph starting with a hidden comment marker keep the caret
        // and selection start after the hidden marker so typing/replacing never deletes the opening marker.
        let editMD = """
        First paragraph before the commented one.

        <span></span><!--c:b2c4-->Releases go out on Fridays<!--/c:b2c4--> unless a check fails.

        <!-- hashbrown:comments
        b2c4 · agents · 2026-12-09 08:02 · Fridays even before a holiday?
        -->
        """
        func makeEditPage() -> Page {
            let p = Page(editMD)
            p.view.setFrameSize(NSSize(width: 900, height: 600))
            p.view.layoutManager?.ensureLayout(for: p.view.textContainer!)
            let atOut = (p.view.string as NSString).range(of: "out on").location
            p.view.setSelectedRange(NSRange(location: atOut, length: 0))
            return p
        }

        // ⌘← then ⇧→ and type "r" lowercases "Releases" inside the markers without dropping the comment.
        let p1 = makeEditPage()
        let expectedAtR = (p1.view.string as NSString).range(of: "Releases").location
        p1.view.doCommand(by: #selector(NSResponder.moveToLeftEndOfLine(_:)))
        expect(p1.view.selectedRange() == NSRange(location: expectedAtR, length: 0),
               "⌘← on a line-start commented paragraph lands after the hidden opening marker",
               "got=\(p1.view.selectedRange()) expected={\(expectedAtR), 0}")
        p1.view.doCommand(by: #selector(NSResponder.moveRightAndModifySelection(_:)))
        p1.view.insertText("r", replacementRange: NSRange(location: NSNotFound, length: 0))
        expectSaved(p1, editMD.replacingOccurrences(of: "Releases", with: "releases"),
                    "⌘← then ⇧→ and typing keeps the shielded opening marker intact")
        expect(p1.view.commentSpans.map(\.id) == ["b2c4"],
               "comment span remains active after ⌘← ⇧→ edit", "\(p1.view.commentSpans)")

        // ⌃A (moveToBeginningOfParagraph) lands after the hidden opening marker too.
        let p2 = makeEditPage()
        p2.view.doCommand(by: #selector(NSResponder.moveToBeginningOfParagraph(_:)))
        expect(p2.view.selectedRange() == NSRange(location: expectedAtR, length: 0),
               "⌃A on a line-start commented paragraph lands after the hidden opening marker",
               "got=\(p2.view.selectedRange()) expected={\(expectedAtR), 0}")

        // ⇧⌘← from inside the commented phrase then typing replaces only the visible prefix and keeps the marker.
        let p3 = makeEditPage()
        p3.view.doCommand(by: #selector(NSResponder.moveToLeftEndOfLineAndModifySelection(_:)))
        p3.view.insertText("Shipments go ", replacementRange: NSRange(location: NSNotFound, length: 0))
        expectSaved(p3, editMD.replacingOccurrences(of: "Releases go ", with: "Shipments go "),
                    "⇧⌘← from inside a line-start comment then typing keeps the opening marker intact")
        expect(p3.view.commentSpans.map(\.id) == ["b2c4"],
               "comment span remains active after ⇧⌘← edit", "\(p3.view.commentSpans)")

        // ⌘← then ⇧⌥→ (select first word) then typing preserves the opening marker.
        let p4 = makeEditPage()
        p4.view.doCommand(by: #selector(NSResponder.moveToLeftEndOfLine(_:)))
        p4.view.doCommand(by: #selector(NSResponder.moveWordRightAndModifySelection(_:)))
        p4.view.insertText("Shipments", replacementRange: NSRange(location: NSNotFound, length: 0))
        expectSaved(p4, editMD.replacingOccurrences(of: "Releases", with: "Shipments"),
                    "⌘← then ⇧⌥→ and typing keeps the opening marker intact")

        // moveToBeginningOfLine lands after the opening marker, and ⌥← from the first visible word crosses cleanly
        // onto the preceding paragraph without getting stuck on or inside the hidden marker.
        let p5 = makeEditPage()
        p5.view.doCommand(by: #selector(NSResponder.moveToBeginningOfLine(_:)))
        expect(p5.view.selectedRange() == NSRange(location: expectedAtR, length: 0),
               "moveToBeginningOfLine lands after the hidden opening marker",
               "got=\(p5.view.selectedRange()) expected={\(expectedAtR), 0}")
        p5.view.doCommand(by: #selector(NSResponder.moveWordLeft(_:)))
        let oneLoc = (p5.view.string as NSString).range(of: "one").location
        expect(p5.view.selectedRange().location <= oneLoc + 4,
               "⌥← from the first word of a commented paragraph crosses onto the preceding paragraph",
               "got=\(p5.view.selectedRange()) oneLoc=\(oneLoc)")

        // ⇧⌘← from after the closing marker selects both markers together so typing leaves no orphan marker behind.
        let p6 = makeEditPage()
        let atUnless = (p6.view.string as NSString).range(of: "unless").location
        p6.view.setSelectedRange(NSRange(location: atUnless, length: 0))
        p6.view.doCommand(by: #selector(NSResponder.moveToLeftEndOfLineAndModifySelection(_:)))
        p6.view.insertText("Shipments ", replacementRange: NSRange(location: NSNotFound, length: 0))
        expect(!p6.saved.contains("<!--c:b2c4-->") && !p6.saved.contains("<!--/c:b2c4-->")
               && p6.saved.contains("\n\nShipments unless a check fails."),
               "⇧⌘← from after the closing marker removes both markers together without stranding an orphan",
               p6.saved)

        // ⇧⌘→ from inside a comment that ends the line keeps its closing marker intact.
        let lineEndMD = """
        Hello <!--c:e1e1-->world today<!--/c:e1e1-->

        <!-- hashbrown:comments
        e1e1 · agents · 2026-12-09 08:05 · End of line
        -->
        """
        let p7 = Page(lineEndMD)
        p7.view.setFrameSize(NSSize(width: 900, height: 600))
        p7.view.layoutManager?.ensureLayout(for: p7.view.textContainer!)
        let atToday = (p7.view.string as NSString).range(of: "today").location
        p7.view.setSelectedRange(NSRange(location: atToday, length: 0))
        p7.view.doCommand(by: #selector(NSResponder.moveToRightEndOfLineAndModifySelection(_:)))
        p7.view.insertText("now", replacementRange: NSRange(location: NSNotFound, length: 0))
        expectSaved(p7, lineEndMD.replacingOccurrences(of: "today", with: "now"),
                    "⇧⌘→ from inside a line-end comment keeps the closing marker intact")
        expect(p7.view.commentSpans.map(\.id) == ["e1e1"],
               "comment span remains active after ⇧⌘→ edit", "\(p7.view.commentSpans)")
    }

    /// A run gets a home folder of its own, new and empty, and removes it when it ends. The app's code writes
    /// its settings, `Application Support/Hashbrown/ql.json` and the sidebar's record in Caches, and a check
    /// run wrote all three into the home of whoever ran it: Quick Look then read the checks' settings, not
    /// the person's, until the app was next opened.
    ///
    /// The system reads `CFFIXED_USER_HOME` once, when the process starts, so the checks set it and start
    /// themselves again. Nothing else is done first. That moves the files but not the settings, which the
    /// system keeps in the real home whatever this says; those go to a file named by its path.
    private static func moveToOwnHome() {
        if let home = getenv("HASHBROWN_CHECKS_HOME") {
            let own = URL(fileURLWithPath: String(cString: home), isDirectory: true)
            guard FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path == own.standardizedFileURL.path,
                  // Not in Library/Preferences: a path there is taken for the settings of that name, the real ones.
                  let settings = UserDefaults(suiteName: own.appendingPathComponent("Settings/hashbrown-checks").path) else {
                print("The checks didn't get a home folder of their own; not running in yours.")
                exit(2)
            }
            UserDefaults.hashbrown = settings
            standardSettings = UserDefaults.standard.persistentDomain(forName: ProcessInfo.processInfo.processName)
            atexit {
                guard let home = getenv("HASHBROWN_CHECKS_HOME") else { return }
                try? FileManager.default.removeItem(atPath: String(cString: home))
            }
            return
        }
        var folder = Array((NSTemporaryDirectory() + "hashbrown-checks-XXXXXX").utf8CString)
        guard mkdtemp(&folder) != nil, let binary = Bundle.main.executablePath else {
            print("The checks couldn't make a home folder of their own; not running in yours.")
            exit(2)
        }
        setenv("CFFIXED_USER_HOME", folder, 1)
        setenv("HASHBROWN_CHECKS_HOME", folder, 1)
        execv(binary, CommandLine.unsafeArgv)
        print("The checks couldn't start in a home folder of their own; not running in yours.")
        exit(2)
    }

    /// The checks the full run takes by name, in its order, after the edits written out in `main`.
    private static let named: [(name: String, run: @MainActor () -> Void)] = [
        ("checkBlocks", checkBlocks),
        ("checkTypedBold", checkTypedBold),
        ("checkHTML", checkHTML),
        ("checkInlineHTML", checkInlineHTML),
        ("checkFootnotes", checkFootnotes),
        ("checkReferenceLinks", checkReferenceLinks),
        ("checkWikiLinks", checkWikiLinks),
        ("checkLinkedFiles", checkLinkedFiles),
        ("checkLinkedFileShowsTheLink", checkLinkedFileShowsTheLink),
        ("checkLinkBackToUnsavedPage", checkLinkBackToUnsavedPage),
        ("checkLinksIntoHiddenFolders", checkLinksIntoHiddenFolders),
        ("checkHTMLEditing", checkHTMLEditing),
        ("checkWideTables", checkWideTables),
        ("checkWideTableReads", checkWideTableReads),
        ("checkPinnedHeaderAfterResize", checkPinnedHeaderAfterResize),
        ("checkTableEditStrips", checkTableEditStrips),
        ("checkTableEditDetails", checkTableEditDetails),
        ("checkTableEditFocus", checkTableEditFocus),
        ("checkTableActionsListedOnce", checkTableActionsListedOnce),
        ("checkTableCellsFocusAndCount", checkTableCellsFocusAndCount),
        ("checkDiagramArrowheads", checkDiagramArrowheads),
        ("checkArrowheadsAtTheDestination", checkArrowheadsAtTheDestination),
        ("checkFlowchartLaysOut", checkFlowchartLaysOut),
        ("checkDiagramKinds", checkDiagramKinds),
        ("checkSourceEditorsApply", checkSourceEditorsApply),
        ("checkDiagramFollowsTyping", checkDiagramFollowsTyping),
        ("checkInlineMathIsRead", checkInlineMathIsRead),
        ("checkJSONBarFits", checkJSONBarFits),
        ("checkBrokenJSONSaysWhere", checkBrokenJSONSaysWhere),
        ("checkJSONFolds", checkJSONFolds),
        ("checkJSONLinesReadable", checkJSONLinesReadable),
        ("checkOpenedURLsRoute", checkOpenedURLsRoute),
        ("checkWindowsTabAlike", checkWindowsTabAlike),
        ("checkDetailsStayOpen", checkDetailsStayOpen),
        ("checkHTMLBlocksNamed", checkHTMLBlocksNamed),
        ("checkMissingPicturePlaceholder", checkMissingPicturePlaceholder),
        ("checkWebImagesOffHidesFetchedOnes", checkWebImagesOffHidesFetchedOnes),
        ("checkMatchSystemTakesBackTheWindowsLook", checkMatchSystemTakesBackTheWindowsLook),
        ("checkIncremental", checkIncremental),
        ("checkUndo", checkUndo),
        ("checkWatcher", checkWatcher),
        ("checkReloadSaysWhatChanged", checkReloadSaysWhatChanged),
        ("checkPageMemory", checkPageMemory),
        ("checkEditorReview", checkEditorReview),
        ("checkTypography", checkTypography),
        ("checkSettings", checkSettings),
        ("checkCommandLineInstall", checkCommandLineInstall),
        ("checkHelpPage", checkHelpPage),
        ("checkKnowsItOpensMarkdown", checkKnowsItOpensMarkdown),
        ("checkWorkspaceFieldNamed", checkWorkspaceFieldNamed),
        ("checkSaveWorkspaceSheet", checkSaveWorkspaceSheet),
        ("checkStartPane", checkStartPane),
        ("checkStartWindow", checkStartWindow),
        ("checkViewPill", checkViewPill),
        ("checkPaintBox", checkPaintBox),
        ("checkPalette", checkPalette),
        ("checkPaletteLookup", checkPaletteLookup),
        ("checkPaletteAliases", checkPaletteAliases),
        ("checkPaletteLeftArrow", checkPaletteLeftArrow),
        ("checkCustomThemes", checkCustomThemes),
        ("checkPaletteTypography", checkPaletteTypography),
        ("checkPaletteFileActions", checkPaletteFileActions),
        ("checkPaletteNewFileActions", checkPaletteNewFileActions),
        ("checkPaletteWorkspaceActions", checkPaletteWorkspaceActions),
        ("checkPaletteTabActions", checkPaletteTabActions),
        ("checkFileFont", checkFileFont),
        ("checkImageSizes", checkImageSizes),
        ("checkWordCount", checkWordCount),
        ("checkSpellingReview", checkSpellingReview),
        ("checkSpellChecking", checkSpellChecking),
        ("checkAtLinks", checkAtLinks),
        ("checkAtCreateAndLink", checkAtCreateAndLink),
        ("checkFindFloats", checkFindFloats),
        ("checkTopBar", checkTopBar),
        ("checkAClosedTabLetsGo", checkAClosedTabLetsGo),
        ("checkAClosedTabLeavesThePlaceAskedFor", checkAClosedTabLeavesThePlaceAskedFor),
        ("checkHistoryBeside", checkHistoryBeside),
        ("checkPageFollowsItsDocument", checkPageFollowsItsDocument),
        ("checkALinkOpensItsFile", checkALinkOpensItsFile),
        ("checkTabsInSidebar", checkTabsInSidebar),
        ("checkNewFile", checkNewFile),
        ("checkNewFileOpensInOwnTab", checkNewFileOpensInOwnTab),
        ("checkReopenClosedTab", checkReopenClosedTab),
        ("checkWorkspaceSwitcher", checkWorkspaceSwitcher),
        ("checkPinnedFiles", checkPinnedFiles),
        ("checkTemplates", checkTemplates),
        ("checkFromAgents", checkFromAgents),
        ("checkSendToAgent", checkSendToAgent),
        ("checkTableCells", checkTableCells),
        ("checkFactSheetTableSource", checkFactSheetTableSource),
        ("checkCopyMarkdown", checkCopyMarkdown),
        ("checkCopyLocation", checkCopyLocation),
        ("checkTableOfContents", checkTableOfContents),
        ("checkFolderReview", checkFolderReview),
        ("checkHeadingNavigation", checkHeadingNavigation),
        ("checkHeadingPickerShowsMore", checkHeadingPickerShowsMore),
        ("checkSlashListLooks", checkSlashListLooks),
        ("checkFindReplace", checkFindReplace),
        ("checkScrolledHeadingNavigation", checkScrolledHeadingNavigation),
        ("checkTableCommandReturn", checkTableCommandReturn),
        ("checkReadTableNeverChanges", checkReadTableNeverChanges),
        ("checkTableControlsAndPaste", checkTableControlsAndPaste),
        ("checkSplitMarkers", checkSplitMarkers),
        ("checkSourcePaneColours", checkSourcePaneColours),
        ("checkMermaidSourceTyping", checkMermaidSourceTyping),
        ("checkCalloutTyping", checkCalloutTyping),
        ("checkSourceEditorsSave", checkSourceEditorsSave),
        ("checkJSON", checkJSON),
        ("checkHTMLFile", checkHTMLFile),
        ("checkHTMLWebKit", checkHTMLWebKit),
        ("checkSidebarFolders", checkSidebarFolders),
        ("checkThePageLetsOldBlocksGo", checkThePageLetsOldBlocksGo),
        ("checkADeletedBlocksViewGoes", checkADeletedBlocksViewGoes),
        ("checkUnreadMarks", checkUnreadMarks),
        ("checkSidebarKeepsFileScrollOnSelection", checkSidebarKeepsFileScrollOnSelection),
        ("checkSidebarScrollInDocumentWindow", checkSidebarScrollInDocumentWindow),
        ("checkOutlineResize", checkOutlineResize),
        ("checkTabRow", checkTabRow),
        ("checkTheTabsScroll", checkTheTabsScroll),
        ("checkSidebarColumn", checkSidebarColumn),
        ("checkOutlineSplitsByContent", checkOutlineSplitsByContent),
        ("checkSidebarOffersFolderAndKinds", checkSidebarOffersFolderAndKinds),
        ("checkSearchInFiles", checkSearchInFiles),
        ("checkLinksToALine", checkLinksToALine),
        ("checkCommandClickPaths", checkCommandClickPaths),
        ("checkCopyForOtherApps", checkCopyForOtherApps),
        ("checkNarrowPage", checkNarrowPage),
        ("checkGitRunsNoRepositoryProgram", checkGitRunsNoRepositoryProgram),
        ("checkHistoryListsMerges", checkHistoryListsMerges),
        ("checkHistoryOpensEveryVersion", checkHistoryOpensEveryVersion),
        ("checkHistoryBaseLetsGo", checkHistoryBaseLetsGo),
        ("checkHistoryBaseTransitions", checkHistoryBaseTransitions),
        ("checkEditCardsAreNeverEmpty", checkEditCardsAreNeverEmpty),
        ("checkWholeBlockCards", checkWholeBlockCards),
        ("checkAddedBlockShownOnce", checkAddedBlockShownOnce),
        ("checkRemovalMarkedWhereItWas", checkRemovalMarkedWhereItWas),
        ("checkChangesMarkedWhereTheyAre", checkChangesMarkedWhereTheyAre),
        ("checkComparePane", checkComparePane),
        ("checkHistoryWording", checkHistoryWording),
        ("checkHistoryFollowsANewCommit", checkHistoryFollowsANewCommit),
        ("checkHistoryOpensOnOneCommit", checkHistoryOpensOnOneCommit),
        ("checkVersionHistory", checkVersionHistory),
        ("checkSidebarLetsGo", checkSidebarLetsGo),
        ("checkWatchPassesOverBuilds", checkWatchPassesOverBuilds),
        ("checkCommentsHidden", checkCommentsHidden),
        ("checkCommentMarks", checkCommentMarks),
        ("checkCommentAdd", checkCommentAdd),
        ("checkCommentReplyAndResolve", checkCommentReplyAndResolve),
        ("checkCommentsStripped", checkCommentsStripped),
        ("checkCommentReviewFixes", checkCommentReviewFixes),
        ("checkCommentLineStartShield", checkCommentLineStartShield),
        ("checkCommentIconClick", checkCommentIconClick),
        ("checkCommentParagraphSpacing", checkCommentParagraphSpacing),
    ]

    /// What `--only` runs: those, and the ones the full run has elsewhere or not at all.
    private static let runnable = named + [
        ("checkUpdateChoiceCarriesOver", checkUpdateChoiceCarriesOver),
        ("checkRandomEdits", checkRandomEdits),
        ("checkPerformance", checkPerformance),
    ]

    /// `--only checkUndo [checkTableCells …]`: those checks alone, in the order given.
    private static func only(_ names: [String]) -> Bool {
        let unknown = names.filter { name in !runnable.contains { $0.name == name } }
        guard !names.isEmpty, unknown.isEmpty else {
            print("no check named \(unknown.joined(separator: ", ")); --only takes one or more of:\n" + runnable.map(\.name).sorted().joined(separator: "\n"))
            return false
        }
        for name in names { runnable.first { $0.name == name }?.run() }
        return true
    }

    /// Select All and a keystroke on a 1 MB page, each under a budget, so a feature that adds work to every
    /// selection change or edit fails here: a word count that recounted on each did (377 ms on Select All), and
    /// only a probe written by hand found it. Not in the full run, which is built without optimization:
    ///   OPT=-O scripts/check.sh --only checkPerformance
    static func checkPerformance() {
        guard !_isDebugAssertConfiguration() else {
            return expect(false, "the budgets are for an optimized build: OPT=-O scripts/check.sh --only checkPerformance")
        }
        func median(_ times: Int, _ body: () -> Void) -> Double {
            (0..<times).map { _ in
                let start = DispatchTime.now().uptimeNanoseconds
                autoreleasepool(invoking: body)
                return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            }.sorted()[times / 2]
        }
        func hold(_ took: Double, under budget: Double, _ label: String) {
            expect(took < budget, label + String(format: ": %.1f ms, budget %.0f ms", took, budget))
        }
        let section = "## Section\n\n" + String(repeating: "An agent writes a **report** with a [link](notes.md) and `code` in it. ", count: 6)
            + "\n\n- one item\n- another item\n\n"
        let page = Page(String(repeating: section, count: 1_048_576 / section.utf8.count + 1) + "The end.\n")
        let shown = AppState.shared.showWordCount
        defer { AppState.shared.showWordCount = shown }
        for counting in [false, true] {
            AppState.shared.showWordCount = counting
            let with = counting ? "with the word count shown" : "with the word count hidden"
            hold(median(5) {
                page.view.setSelectedRange(NSRange(location: 0, length: 0))
                page.view.selectAll(nil)
            }, under: 40, "Select All on a 1 MB page, \(with)")
            page.view.setSelectedRange(NSRange(location: (page.view.string as NSString).range(of: "The end").location, length: 0))
            hold(median(15) { page.type("x") }, under: 250, "a keystroke on a 1 MB page, \(with)")
        }
    }

    static func main() {
        setbuf(stdout, nil)
        moveToOwnHome()
        _ = NSApplication.shared
        if let flag = CommandLine.arguments.firstIndex(of: "--render") {
            exit(render(Array(CommandLine.arguments[(flag + 1)...])) ? 0 : 2)
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--settings"), CommandLine.arguments.count > flag + 1 {
            exit(renderSettings(to: CommandLine.arguments[flag + 1]) ? 0 : 2)
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--polish-pictures"), CommandLine.arguments.count > flag + 2 {
            exit(polishPictures(to: CommandLine.arguments[flag + 1], factSheet: CommandLine.arguments[flag + 2]) ? 0 : 2)
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--html-pictures"), CommandLine.arguments.count > flag + 2 {
            exit(htmlPictures(URL(fileURLWithPath: CommandLine.arguments[flag + 1]), folder: URL(fileURLWithPath: CommandLine.arguments[flag + 2])) ? 0 : 2)
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--history-pictures"), CommandLine.arguments.count > flag + 1 {
            exit(historyPictures(to: CommandLine.arguments[flag + 1]) ? 0 : 2)
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--workspace-header-pictures"), CommandLine.arguments.count > flag + 1 {
            exit(workspaceHeaderPictures(to: CommandLine.arguments[flag + 1]) ? 0 : 2)
        }
        if let flag = CommandLine.arguments.firstIndex(of: "--only") {
            exit(only(Array(CommandLine.arguments[(flag + 1)...])) ? (failures == 0 ? 0 : 1) : 2)
        }
        if CommandLine.arguments.contains("--editor-checks") {
            checkEditorReview()
            checkTypography()
            checkBlocks()
            checkSlashListLooks()
            checkAtLinks()
            checkAtCreateAndLink()
            checkSettings()
            exit(failures == 0 ? 0 : 1)
        }
        if CommandLine.arguments.contains("--html-checks") {
            checkHTMLFile()
            checkHTMLWebKit()
            exit(failures == 0 ? 0 : 1)
        }
        // `--window-checks`: the checks of the window's bar, tabs and sidebar alone, and of a page that takes
        // another file, which a change there runs first.
        if CommandLine.arguments.contains("--window-checks") {
            checkTopBar()
            checkAClosedTabLetsGo()
            checkAClosedTabLeavesThePlaceAskedFor()
            checkVersionHistory()
            checkPageFollowsItsDocument()
            checkALinkOpensItsFile()
            checkTabsInSidebar()
            checkNewFile()
            checkNewFileOpensInOwnTab()
            checkReopenClosedTab()
            checkWorkspaceSwitcher()
            checkPinnedFiles()
            checkTemplates()
            checkTheTabsScroll()
            checkFromAgents()
            checkSendToAgent()
            exit(failures == 0 ? 0 : 1)
        }
        if CommandLine.arguments.contains("--cold-spell") {
            exit(checkColdSpell() ? 0 : 1)
        }
        if CommandLine.arguments.contains("--comments-checks") {
            checkCommentsHidden()
            checkCommentMarks()
            checkCommentAdd()
            checkCommentReplyAndResolve()
            checkCommentsStripped()
            checkCommentReviewFixes()
            checkCommentLineStartShield()
            checkCommentIconClick()
            checkCommentParagraphSpacing()
            exit(failures == 0 ? 0 : 1)
        }
        // `--random-edits 200`: the random edits that many times over, stopping at the first disagreement
        // with every step that led to it. For a failure that shows once in many runs.
        if let flag = CommandLine.arguments.firstIndex(of: "--random-edits"), CommandLine.arguments.count > flag + 1, let times = Int(CommandLine.arguments[flag + 1]) {
            for run in 1...max(1, times) where !randomEdits(trace: true).isEmpty {
                print("disagreed on run \(run) of \(times)")
                exit(1)
            }
            print("no disagreement in \(times) runs")
            exit(0)
        }

        let rich = """
        7. **Important** [site](https://example.com)
        8. second

        > A *quoted* [link](https://q.example)

        See ![logo](a.png) inline, with **bold**, *italic*, `code` and ~~gone~~.

        - [ ] open task
        - [x] done task
          1. nested
          2. more

        ```swift
        let x = 1
        ```

        | a | b |
        |---|---|
        | 1 | [two](https://two.example) |

        > [!NOTE]
        > A callout with a [link](https://c.example).

        Edit me here.

        """

        checkUpdateChoiceCarriesOver()

        var page = Page(rich)
        page.type("X", after: "Edit me")
        expectSaved(page, rich.replacingOccurrences(of: "Edit me here.", with: "Edit meX here."), "editing one paragraph leaves every other block as written")

        page = Page(rich)
        page.type("Y", after: "second")
        expectSaved(page, rich.replacingOccurrences(of: "8. second", with: "8. secondY"), "an edited list keeps its numbering, bold and links")

        page = Page(rich)
        page.type("Z", after: "nested")
        expectSaved(page, rich.replacingOccurrences(of: "1. nested", with: "1. nestedZ"), "an edited task list keeps its boxes and nested list")

        page = Page(rich)
        page.type("Q", after: "A ")
        expectSaved(page, rich.replacingOccurrences(of: "> A *quoted*", with: "> A Q*quoted*"), "an edited quote keeps its italics and link")

        page = Page(rich)
        page.type("W", after: "See")
        expectSaved(page, rich.replacingOccurrences(of: "See ![logo]", with: "SeeW ![logo]"), "an edited paragraph keeps its image and styles")

        let nested = "> before\n>\n> # heading\n>\n> after\n\nother\n"
        page = Page(nested)
        page.type("1", after: "other")
        page.type("2", after: "other1")
        expectSaved(page, "> before\n>\n> # heading\n>\n> after\n\nother12\n", "a quote holding a heading survives two edits nearby")

        page = Page(nested)
        page.type("3", after: "after")
        page.type("4", after: "before")
        expectSaved(page, "> before4\n>\n> # heading\n>\n> after3\n\nother\n", "edits inside that quote keep the heading in it")

        page = Page("One paragraph here.\n")
        page.type(NSAttributedString(string: "pasted "), after: "One ")
        page.type("!", after: "here.")
        expectSaved(page, "One pasted paragraph here.!\n", "pasted text without page styling joins its paragraph")

        page = Page("Start.\n")
        page.pressReturn(after: "Start.")
        page.type("Next")
        page.type(" more", after: "Next")
        expect(!page.saved.isEmpty && Set(page.controller.document.blocks.map(\.id)).count == page.controller.document.blocks.count,
               "every block keeps a unique id through edits", page.saved)

        page = Page("Make this bold text.\n")
        page.view.setSelectedRange((page.view.string as NSString).range(of: "bold "))
        page.controller.toggleTrait(.boldFontMask)
        expectSaved(page, "Make this **bold** text.\n", "bolding a phrase with its trailing space still saves as bold")

        page = Page("First half. Second half.\n")
        page.pressReturn(after: "First half.")
        expect(page.saved.contains("First half.") && page.saved.contains("Second half.") && page.saved.contains("\n\n"),
               "Return splits a paragraph in two", page.saved)

        page = Page("## Title *here*\n\nBody.\n")
        page.type("s", after: "Title")
        expectSaved(page, "## Titles *here*\n\nBody.\n", "an edited heading keeps its level and italics")

        page = Page("```js\nlet a = 1\n```\n\nBody.\n")
        page.type("0", after: "= 1")
        expectSaved(page, "```js\nlet a = 10\n```\n\nBody.\n", "an edited code block keeps its language")

        page = Page("> outer\n>\n> > inner *one*\n\nBody.\n")
        page.type("!", after: "outer")
        expectSaved(page, "> outer!\n>\n> > inner *one*\n\nBody.\n", "editing a quote leaves the quote inside it alone")

        page = Page("Look ![](pics/cat.png) here.\n\nBody.\n")
        page.type("!", after: "here.")
        expect(page.saved.contains("](pics/cat.png)"), "an image with no alt text survives an edit beside it", page.saved)

        page = Page("Line one\nline two\n\nBody.\n")
        page.type("X", after: "two")
        expectSaved(page, "Line one\nline twoX\n\nBody.\n", "a paragraph's line breaks survive an edit")

        page = Page("- a\n- b\n")
        page.pressReturn(after: "b")
        page.type("c")
        expect(page.saved.hasPrefix("- a\n- b\n- c"), "Return in a list adds an item", page.saved)

        // Found by Codex's step 1 pass.
        func edited(_ source: String, after needle: String, _ expected: String, _ label: String) {
            let page = Page(source)
            page.type("X", after: needle)
            expectSaved(page, expected, label)
        }
        func backspace(_ page: Page, before needle: String) {
            page.view.setSelectedRange(NSRange(location: (page.view.string as NSString).range(of: needle).location, length: 0))
            page.view.deleteBackward(nil)
        }

        page = Page("Alpha\n\nBeta\n")
        backspace(page, before: "Beta")
        expectSaved(page, "AlphaBeta\n", "backspace at a paragraph's start joins it to the one above")
        page.type("X", after: "Beta")
        expectSaved(page, "AlphaBetaX\n", "and the joined paragraph stays joined")

        page = Page("## Alpha\n\nBeta\n")
        backspace(page, before: "Beta")
        expectSaved(page, "## AlphaBeta\n", "backspace joins a paragraph onto a heading")

        page = Page("Alpha\n\nBeta\n\nGamma\n")
        let from = (page.view.string as NSString).range(of: "pha").location
        page.view.setSelectedRange(NSRange(location: from, length: NSMaxRange((page.view.string as NSString).range(of: "Be")) - from))
        page.view.deleteBackward(nil)
        expectSaved(page, "Alta\n\nGamma\n", "deleting across paragraphs joins what's left")

        page = Page("Before.\n\n| a | b |\n|---|---|\n| 1 | 2 |\n")
        backspace(page, before: "\u{FFFC}")
        expect(page.saved.contains("| 1 | 2 |"), "deleting the break before a table keeps the table", page.saved)

        edited("> outer\n>\n> > Intro\n> >\n> > ```swift\n> > let a = 1\n> > ```\n\nBody.\n", after: "= 1",
               "> outer\n>\n> > Intro\n> >\n> > ```swift\n> > let a = 1X\n> > ```\n\nBody.\n", "code in a quote in a quote survives an edit to it")
        edited("> outer\n>\n> > Intro\n> >\n> > 7. alpha\n> > 8. beta\n\nBody.\n", after: "beta",
               "> outer\n>\n> > Intro\n> >\n> > 7. alpha\n> > 8. betaX\n\nBody.\n", "a list in a quote in a quote keeps its numbers")
        edited("> outer\n>\n> > middle\n> >\n> > > deepest **bold**\n\nBody.\n", after: "deepest",
               "> outer\n>\n> > middle\n> >\n> > > deepestX **bold**\n\nBody.\n", "a third-level quote keeps its depth")
        // An edit beside the quoted table keeps its rule row as written too.
        edited("> Look:\n>\n> | a | b |\n> |---|---|\n> | 1 | 2 |\n\nBody.\n", after: "Look",
               "> LookX:\n>\n> | a | b |\n> |---|---|\n> | 1 | 2 |\n\nBody.\n", "a table in a quote survives an edit beside it")

        edited("See ![a](same.png)![b](same.png) here.\n", after: "here", "See ![a](same.png)![b](same.png) hereX.\n", "two images of one file stay two")
        edited("See ![cat](cat.png) here.\n", after: "ca", "See ![caXt](cat.png) here.\n", "typing inside alt text edits the alt text")
        edited("See ![](cat.png) here.\n", after: "here", "See ![](cat.png) hereX.\n", "empty alt text stays empty")

        page = Page("> Alpha\n>\n> Beta\n\nOutside\n")
        page.view.setSelectedRange(NSRange(location: (page.view.string as NSString).range(of: "Beta").location, length: 0))
        page.controller.setHeading(2)
        expectSaved(page, "> Alpha\n>\n> ## Beta\n\nOutside\n", "a heading in a quote changes only that paragraph")

        page = Page("Alpha *italic*\n\nBeta\n")
        page.view.setSelectedRange(NSRange(location: 2, length: 0))
        page.controller.setHeading(2)
        expectSaved(page, "## Alpha *italic*\n\nBeta\n", "making a heading keeps italics")
        page.controller.setHeading(0)
        expectSaved(page, "Alpha *italic*\n\nBeta\n", "and back to a paragraph")

        edited("## A **bold** title\n\nBody.\n", after: "title", "## A **bold** titleX\n\nBody.\n", "bold inside a heading survives an edit")
        edited("# Title\r\n\r\nKeep.\r\n\r\nEdit.\r\n", after: "Edit", "# Title\r\n\r\nKeep.\r\n\r\nEditX.\r\n", "Windows line endings stay")
        edited("\n\n# Title\n\n\nKeep.\n\n\nEdit.\n\n", after: "Edit", "\n\n# Title\n\n\nKeep.\n\n\nEditX.\n\n", "blank lines between blocks stay")
        edited("Keep.\n\nEdit.", after: "Edit", "Keep.\n\nEditX.", "a file without a final newline stays that way")
        edited("# Title\nText right under it.\n", after: "Text", "# Title\nTextX right under it.\n", "a paragraph right under its heading stays there")

        page = Page("")
        page.view.setSelectedRange(NSRange(location: 0, length: 0))
        page.type("Hello")
        expectSaved(page, "Hello\n", "typing into an empty page")

        page = Page("# A\n\nBody.\n")
        page.view.setSelectedRange(NSRange(location: 0, length: (page.view.string as NSString).length))
        page.view.deleteBackward(nil)
        expectSaved(page, "", "deleting everything saves an empty file")
        page.type("New")
        expectSaved(page, "New\n", "and what's typed next is a paragraph")

        page = Page("- [ ] first\n- [x] second\n")
        page.view.setSelectedRange(NSRange(location: (page.view.string as NSString).range(of: "first").location, length: 0))
        page.controller.toggleTaskAtCaret()
        expectSaved(page, "- [x] first\n- [x] second\n", "Toggle Task ticks the box on the caret's line")
        let boxes = (page.view.accessibilityChildren() ?? []).compactMap { $0 as? TaskBoxElement }
        expect(boxes.count == 2 && boxes.map { $0.accessibilityLabel() } == ["first", "second"], "VoiceOver sees each task as a checkbox", "\(boxes.map { $0.accessibilityLabel() })")
        page.controller.setEditing(false)
        expect(boxes.first?.accessibilityPerformPress() == false, "pressing one while reading does nothing")
        page.controller.setEditing(true)
        _ = boxes.last?.accessibilityPerformPress()
        expectSaved(page, "- [x] first\n- [ ] second\n", "and while editing it toggles and saves")

        // Round 3: elements VoiceOver holds on to after the text changes.
        page = Page("- [ ] Alpha\n- [ ] Beta\n")
        let before = (page.view.accessibilityChildren() ?? []).compactMap { $0 as? TaskBoxElement }
        page.controller.sourceEdited("- [ ] Beta\n")
        expect(before.first?.accessibilityPerformPress() == false && page.saved == "- [ ] Beta\n",
               "a task element for a deleted task does nothing", page.saved)

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        let field = LinkField(labelWithString: "")
        field.frame = NSRect(x: 0, y: 0, width: 400, height: 100)
        window.contentView?.addSubview(field)
        var opened: [String] = []
        field.openLink = { opened.append("\($0)"); return true }
        field.showLinks(NSAttributedString(string: "hello", attributes: [.link: "#old"]))
        let link = field.linkElements.first
        expect((link?.accessibilityFrame().width ?? 0) > 0, "a link in a table cell has a real frame", "\(String(describing: link?.accessibilityFrame()))")
        field.showLinks(NSAttributedString(string: "plain"))
        expect(link?.accessibilityPerformPress() == false && opened.isEmpty, "a link the cell no longer shows can't be opened", "\(opened)")

        let diagram = MermaidBlockView(blockID: UUID(), source: "flowchart TD\nA[needle] -->|needle| B[needle needle]", theme: .paper, zoom: 1, editable: false)
        expect(diagram.find("needle") == 4, "diagram find counts every occurrence")
        let shown = (0..<4).map { diagram.highlightMatches(current: $0); return diagram.current ?? -1 }
        expect(Set(shown).count == 3, "each labelled node and edge is its own match", "\(shown)")

        let source = SourceTextView()
        source.allowsUndo = true
        source.string = "Alpha"
        source.setSelectedRange(NSRange(location: 5, length: 0))
        source.insertText("XYZ", replacementRange: source.selectedRange())
        source.replace(with: "B")
        source.undo(nil)
        expect(source.string == "B" && source.undoManager?.canUndo == false, "the Markdown pane's undo can't reach text the page replaced", source.string)

        for check in named { check.run() }

        // The run kept to its own home folder (see `moveToOwnHome`). Last, so it sees what every check wrote.
        let home = FileManager.default.homeDirectoryForCurrentUser
        expect(FileManager.default.fileExists(atPath: home.appendingPathComponent("Library/Application Support/Hashbrown/ql.json").path),
               "the settings Quick Look reads were written in the run's own home folder", home.path)
        expect(UserDefaults.hashbrown !== UserDefaults.standard && UserDefaults.hashbrown.object(forKey: "qlMarkdown") != nil,
               "the app's settings went to the run's own file")
        let standard = UserDefaults.standard.persistentDomain(forName: ProcessInfo.processInfo.processName)
        expect(NSDictionary(dictionary: standard ?? [:]).isEqual(to: standardSettings ?? [:]),
               "and the run left the standard settings as it found them", "before: \(standardSettings ?? [:])\nafter: \(standard ?? [:])")

        print(failures == 0 ? "\nAll app checks passed." : "\n\(failures) app check(s) failed.")
        exit(failures == 0 ? 0 : 1)
    }
}
#endif
