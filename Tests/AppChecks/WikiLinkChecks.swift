#if APP_CHECKS
import AppKit
import SwiftUI

extension AppChecks {
    static func checkLinkedFiles() {
        let root = URL(fileURLWithPath: FolderScan.real(FileManager.default.homeDirectoryForCurrentUser), isDirectory: true)
            .appendingPathComponent("Trail", isDirectory: true)
        let archive = root.appendingPathComponent("Archive", isDirectory: true)
        let start = root.appendingPathComponent("Index.md")
        let middle = root.appendingPathComponent("Lake - West.md")
        let end = archive.appendingPathComponent("Ridge.md")
        do {
            try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
            try Data("[Unrelated](unrelated.md)".utf8).write(to: start)
            try Data("[Missing](log.md)\n".utf8).write(to: middle)
            let controller = PageController()
            let live = "[Lake](Lake%20-%20West.md)\n"
            controller.load(text: live, filename: start.lastPathComponent, url: start)
            func check() -> LinkReport {
                controller.checkLinks()
                let limit = Date().addingTimeInterval(5)
                while controller.linkReport.checkingFiles, Date() < limit {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                }
                return controller.linkReport
            }
            let first = check()
            expect(first.total == 2 && first.issues.map(\.link.target) == ["log.md"] &&
                   first.issues.first?.link.source == middle, "a link in the encoded sibling is checked")
            controller.showLinkReport = false
            controller.linkReportClosed()
            try Data("[Trip](Archive/Ridge.md#route) [Again](Archive/Ridge.md:1)\n".utf8).write(to: middle)
            try Data("# Route\n\n- [Back](../Index.md)\n- [Absent](marker.md)\n- [Map](https://example.org/)\n".utf8).write(to: end)
            try Data("Only beside Index".utf8).write(to: root.appendingPathComponent("marker.md"))
            let report = check()
            expect(report.files == 3 && report.total == 6 && report.web == 1 && report.webLinks.first?.source == end,
                   "each linked file is visited once, including cycles and repeated heading and line links")
            guard let issue = report.issues.first else { return expect(false, "missing file in the archive") }
            expect(report.issues.count == 1 && issue.link.source == end && issue.link.line == 4 &&
                   issue.problem == "No file at \(archive.path)/marker.md", "each link uses its own folder and source line")
            var opened: URL?
            var anchor: Anchor?
            controller.openFile = { url, location, newTab in
                expect(newTab, "opening the result leaves the starting note in its tab")
                opened = url
                anchor = location
            }
            controller.reveal(issue.link)
            expect(!controller.showLinkReport && controller.linkReport == report && opened == nil, "the closing sheet keeps its results until the tab can open")
            controller.linkReportClosed()
            expect(opened == end && anchor == .line(4), "the result opens its source at the broken link")
            guard let opened, let anchor else { return }
            Anchors.pending[opened.standardizedFileURL] = anchor
            let contents = try String(contentsOf: opened, encoding: .utf8)
            let view = DocumentView(document: .constant(HashbrownDocument(text: contents)), fileURL: opened)
            let shown = hosted(view.frame(width: 820, height: 550), dark: false)
            defer { shown.window.contentView = nil; shown.window.toolbar = nil }
            func textView(_ view: NSView) -> HBTextView? {
                if let text = view as? HBTextView { return text }
                return view.subviews.lazy.compactMap(textView).first
            }
            let limit = Date().addingTimeInterval(3)
            while Anchors.pending[opened.standardizedFileURL] != nil, Date() < limit {
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            guard let text = textView(shown.hosting), let page = text.page else { return expect(false, "new note has a text view") }
            let range = (text.string as NSString).range(of: "Absent")
            expect(range.location != NSNotFound && text.layoutManager?.temporaryAttribute(.backgroundColor, atCharacterIndex: range.location, effectiveRange: nil) as? NSColor == page.theme.findCurrent,
                   "a newly opened page highlights the line containing the broken link")
        } catch { expect(false, "prepare linked files", error.localizedDescription) }
    }

    /// Where Check Links says a broken link is, when its words or address are also written elsewhere in its block.
    static func checkLinkedFileLines() {
        let root = URL(fileURLWithPath: FolderScan.real(FileManager.default.homeDirectoryForCurrentUser), isDirectory: true)
            .appendingPathComponent("Trail lines", isDirectory: true)
        let note = root.appendingPathComponent("Note.md")
        let controller = PageController()
        controller.load(text: "[Note](Note.md)", filename: "Index.md", url: root.appendingPathComponent("Index.md"))
        let cases: [(String, String, [Int])] = [
            ("prose that names the file first", "The gone.md file is described\nin [the log](gone.md).\n", [2]),
            ("a list that names the file first", "- gone.md is stale\n- kept\n- see [x](gone.md)\n", [3]),
            ("the same link twice", "- [gone.md](gone.md)\n- kept\n- [gone.md](gone.md)\n", [1, 3]),
            ("a table cell that names the file first", "| a | b |\n|---|---|\n| [x](gone.md) | late.md |\n| z | [y](late.md) |\n", [3, 4]),
            ("a name with a space, in angle brackets", "gone b.md\n[z](<gone b.md>)\n", [2]),
            ("a wiki link under its own word", "gone\n[[gone]]\n", [2]),
            ("an HTML link", "gone.md\n<a href=\"gone.md\">x</a>\n", [2]),
            ("a reference link under its own word", "log\n[log][r]\n\n[r]: gone.md\n", [2]),
        ]
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            for (name, text, lines) in cases {
                try Data(text.utf8).write(to: note)
                let found = LinkReport.scan(controller.document, current: controller.fileURL, scope: WikiScope(controller)).issues.map(\.link.line)
                expect(found == lines, "the report names the link's own line: \(name)", "\(found)")
            }
        } catch { expect(false, "prepare the linked note", error.localizedDescription) }
    }

    /// A folder hidden from the sidebar is still there: a link into it works, and its notes aren't followed.
    static func checkLinksIntoHiddenFolders() {
        let root = URL(fileURLWithPath: FolderScan.real(FileManager.default.homeDirectoryForCurrentUser), isDirectory: true)
            .appendingPathComponent("Trail hidden", isDirectory: true)
        let old = root.appendingPathComponent("Old", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
            try Data("# Route\n\n[Absent](gone.md)\n".utf8).write(to: old.appendingPathComponent("Ridge.md"))
            let controller = PageController()
            controller.workspaceTrees = FolderTrees.listing(json: false, hidden: [old])
            controller.load(text: "[a](Old/Ridge.md) [b](Old/Ridge.md#route) [c](Old/Ridge.md:1) [d](Old/Ridge.md#nowhere)", filename: "Index.md",
                            url: root.appendingPathComponent("Index.md"))
            let report = LinkReport.scan(controller.document, current: controller.fileURL, scope: WikiScope(controller))
            expect(report.issues.map(\.link.text) == ["d"] && report.files == 1,
                   "a link into a hidden folder is a problem only when it leads nowhere", "\(report.issues.map(\.problem)), \(report.files) files")
        } catch { expect(false, "prepare the hidden folder", error.localizedDescription) }
    }

    static func checkWikiLinks() {
        let source = "Read [[Harbor log#Reports|the plan]] and **[[North bank]]**.\n"
        let page = Page(source)
        expect(page.view.string.contains("Read the plan and North bank."), "the page shows the wiki link's words")
        page.type("!", after: "Read")
        expectSaved(page, source.replacingOccurrences(of: "Read", with: "Read!"), "an edit beside wiki links keeps the alias and emphasis")
        if page.view.string.contains("the plan") {
            page.type("new ", after: "the ")
            expectSaved(page, "Read! [[Harbor log#Reports|the new plan]] and **[[North bank]]**.\n", "editing an alias keeps the target")
        }

        let typed = Page("See here.\n")
        typed.type(" [[Pilot notes|plan]", after: "here")
        typed.type("]")
        expect(typed.view.string.contains("See here plan."), "the last bracket turns a wiki link into its label")
        expectSaved(typed, "See here [[Pilot notes|plan]].\n", "typing keeps the wiki syntax on disk")
        let code = Page("`code`\n")
        code.type(" [[Test]", after: "co")
        code.type("]")
        expect(code.view.string.contains("[[Test]]"), "the closing bracket leaves wiki examples in code alone")

        let root = URL(fileURLWithPath: FolderScan.real(FileManager.default.homeDirectoryForCurrentUser), isDirectory: true)
            .appendingPathComponent("Wiki", isDirectory: true)
        let hidden = root.appendingPathComponent("Hidden", isDirectory: true)
        let current = root.appendingPathComponent("Harbor log.md")
        let pilot = root.appendingPathComponent("Pilot.md")
        func wait(_ done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        do {
            try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
            let text = "[[Pilot#Low water|the plan]]\n"
            try Data(text.utf8).write(to: current)
            try Data("# Low water\n\n[[Harbor log]]".utf8).write(to: pilot)
            try Data("[[Harbor log]]".utf8).write(to: hidden.appendingPathComponent("Private.md"))
            let controller = page.controller
            controller.load(text: text, filename: current.lastPathComponent, url: current)
            let viaPicker = root.appendingPathComponent("Soundings.md")
            let note = Page("See here.\n")
            note.controller.load(text: "See here.\n", filename: viaPicker.lastPathComponent, url: viaPicker)
            note.controller.setEditing(true)
            note.view.setSelectedRange((note.view.string as NSString).range(of: "here"))
            guard let choice = note.controller.atRows("Harbor").first(where: { $0.title == current.lastPathComponent })
            else { return expect(false, "the @ picker offers the nearby note") }
            choice.run(note.controller)
            expectSaved(note, "See [Harbor log](Harbor%20log.md).\n", "@ writes the note’s path as a Markdown link")
            try Data(note.saved.utf8).write(to: viaPicker)
            controller.workspaceFolders = [root]
            controller.workspaceTrees = FolderTrees.listing(json: false, hidden: [hidden])
            var opened: URL?
            var anchor: Anchor?
            controller.openFile = { url, location, _ in opened = url; anchor = location }
            controller.open("[[Pilot#Low water|the plan]]")
            wait { opened != nil }
            expect(opened == pilot && anchor == .heading("Low water"), "a wiki link opens the named heading")
            controller.checkLinks()
            wait { !controller.linkReport.checkingFiles }
            expect(controller.linkReport.total == 2 && controller.linkReport.issues.isEmpty, "Check Links follows the wiki note and its backlink once")
            opened = nil
            let palette = Palette(page: controller, workspace: .constant(Workspace()))
            palette.query = "backlinks"
            palette.submit()
            wait { !palette.searchPending }
            expect(palette.step == .backlinks && Set(palette.rows.map(\.title)) == ["Pilot.md", "Soundings.md"],
                   "backlinks include both @ and wiki links and omit the hidden folder")
            palette.query = "Pilot"
            palette.submit()
            expect(opened == pilot && anchor == nil, "choosing the backlink opens its note")
        } catch { expect(false, "prepare wiki notes", error.localizedDescription) }
    }
}
#endif
