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
                while controller.linkReport?.checkingFiles == true, Date() < limit {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                }
                return controller.linkReport ?? LinkReport()
            }
            let first = check()
            expect(first.total == 2 && first.issues.map(\.link.target) == ["log.md"] &&
                   first.issues.first?.link.source == middle, "a link in the encoded sibling is checked")
            controller.linkReport = nil
            try Data("[Trip](Archive/Ridge.md#route) [Again](Archive/Ridge.md:1)\n".utf8).write(to: middle)
            try Data("# Route\n\n- [Back](../Index.md)\n- [Absent](marker.md)\n- [Map](https://example.org/)\n".utf8).write(to: end)
            try Data("Only beside Index".utf8).write(to: root.appendingPathComponent("marker.md"))
            let report = check()
            expect(report.files == 3 && report.total == 6 && report.webLinks.map(\.source) == [end],
                   "each linked file is visited once, including cycles and repeated heading and line links")
            guard let issue = report.issues.first else { return expect(false, "missing file in the archive") }
            expect(report.issues.count == 1 && issue.link.source == end &&
                   issue.problem == "No file at \(archive.path)/marker.md", "each link uses its own note's folder")
            var opened: URL?
            var anchor: Anchor?
            controller.openFile = { url, location, newTab in
                expect(newTab, "opening the result leaves the starting note in its tab")
                opened = url
                anchor = location
            }
            controller.show(issue.link)
            expect(controller.linkReport == nil && opened == nil, "the tab waits for the sheet to close")
            controller.linkReportClosed()
            expect(opened == end && anchor == .link(issue.link), "the result opens the note at the broken link")
        } catch { expect(false, "prepare linked files", error.localizedDescription) }
    }

    /// A result opens its note with the link itself marked, wherever else its words or address are written.
    static func checkLinkedFileShowsTheLink() {
        let root = URL(fileURLWithPath: FolderScan.real(FileManager.default.homeDirectoryForCurrentUser), isDirectory: true)
            .appendingPathComponent("Trail link", isDirectory: true)
        let cases: [(name: String, text: String, marked: String)] = [
            ("prose that names the file first", "The gone.md file is described\nin [THE LOG](gone.md).\n", "THE LOG"),
            ("a list that shows the link as code first", "- write `[x](gone.md)`\n- kept\n- see [THE LOG](gone.md)\n", "THE LOG"),
            ("a wiki link shown as code first", "- write `[[gone]]`\n- kept\n- [[gone|THE LOG]]\n", "THE LOG"),
            ("a name with a space, in angle brackets", "gone b.md\n[THE LOG](<gone b.md>)\n", "THE LOG"),
            ("single quotes in HTML", "gone.md is stale\nand <a href='gone.md'>THE LOG</a>\n", "THE LOG"),
            ("a reference link", "log\n[THE LOG][r]\n\n[r]: gone.md\n", "THE LOG"),
            ("the second of two in one list", "- [log][r]\n- kept\n- [THE LOG](gone.md)\n\n[r]: gone.md\n", "THE LOG"),
            ("the second of two, further down", "[log](gone.md)\n\nKept.\n\n[THE LOG](gone.md)\n", "THE LOG"),
            ("in a table, which is marked whole", "[log](gone.md)\n\n| a |\n|---|\n| [x](gone.md) |\n", "\u{FFFC}"),
            ("a broken inline image", "See ![THE PIC](gone.png) here.\n", "THE PIC"),
            ("an inline image before a link to the same file", "- ![THE PIC](gone.png)\n- [other](gone.png)\n", "THE PIC"),
            ("the second of two inline images in one list", "- ![first](gone.png)\n- ![THE PIC](gone.png)\n", "THE PIC"),
            ("an HTML link with formatting", "Read <a href='gone.md'>the <code>config</code> guide</a>.\n", "the <code>config</code> guide"),
            ("after a formatted HTML link in one list", "- <a href='gone.md'>the <code>config</code> guide</a>\n- [THE LOG](gone.md)\n", "THE LOG"),
            ("two adjacent HTML links", "See <a href='gone.md'>first</a><a href='gone.md'>THE LOG</a>.\n", "THE LOG"),
        ]
        func textView(_ view: NSView) -> HBTextView? {
            if let text = view as? HBTextView { return text }
            return view.subviews.lazy.compactMap(textView).first
        }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            for (index, (name, contents, marked)) in cases.enumerated() {
                let note = root.appendingPathComponent("Note \(index).md")
                try Data(contents.utf8).write(to: note)
                let start = PageController()
                start.load(text: "[Note](<Note \(index).md>)", filename: "Index.md", url: root.appendingPathComponent("Index.md"))
                var report = LinkReport()
                report.follow(start.document, file: start.fileURL, scope: WikiScope(start))
                guard let link = (report.issues.first(where: { $0.link.text == marked }) ?? report.issues.last)?.link else { expect(false, "a broken link: \(name)"); continue }
                Anchors.pending[note.standardizedFileURL] = .link(link)
                let view = DocumentView(document: .constant(HashbrownDocument(text: contents)), fileURL: note)
                let shown = hosted(view.frame(width: 820, height: 550), dark: false)
                defer { shown.window.contentView = nil; shown.window.toolbar = nil }
                let limit = Date().addingTimeInterval(3)
                while Anchors.pending[note.standardizedFileURL] != nil, Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
                guard let text = textView(shown.hosting), let page = text.page, let layout = text.layoutManager else { expect(false, "the note has a text view: \(name)"); continue }
                let washed = (0..<(text.string as NSString).length).filter {
                    layout.temporaryAttribute(.backgroundColor, atCharacterIndex: $0, effectiveRange: nil) as? NSColor == page.theme.findCurrent
                }
                let words = washed.isEmpty ? "" : (text.string as NSString).substring(with: NSRange(location: washed[0], length: washed.count))
                expect(words == marked, "the note opens with its broken link marked: \(name)", words)
            }
        } catch { expect(false, "prepare the linked notes", error.localizedDescription) }
    }

    /// A link back to the open page is checked against the page as it stands, not the copy on disk.
    static func checkLinkBackToUnsavedPage() {
        let root = URL(fileURLWithPath: FolderScan.real(FileManager.default.homeDirectoryForCurrentUser), isDirectory: true)
            .appendingPathComponent("Trail back", isDirectory: true)
        let start = root.appendingPathComponent("Index.md")
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data("# Old name\n".utf8).write(to: start)
            try Data("[new](Index.md#new-name) [old](Index.md#old-name) [[Index#New name]]\n".utf8).write(to: root.appendingPathComponent("Note.md"))
            let page = PageController()
            page.load(text: "# New name\n\n[Note](Note.md)\n", filename: "Index.md", url: start)
            var report = LinkReport()
            report.follow(page.document, file: start, scope: WikiScope(page))
            expect(report.issues.map(\.link.text) == ["old"] && report.files == 2, "a link back uses the open page's headings", "\(report.issues.map(\.problem))")
        } catch { expect(false, "prepare the page and its note", error.localizedDescription) }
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
            var report = LinkReport()
            report.follow(controller.document, file: controller.fileURL, scope: WikiScope(controller))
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
            wait { controller.linkReport?.checkingFiles == false }
            expect(controller.linkReport?.total == 2 && controller.linkReport?.issues.isEmpty == true, "Check Links follows the wiki note and its backlink once")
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
