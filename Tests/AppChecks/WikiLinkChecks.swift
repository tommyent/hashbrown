#if APP_CHECKS
import AppKit
import SwiftUI

extension AppChecks {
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
            wait { controller.linkReport != nil }
            expect(controller.linkReport?.total == 1 && controller.linkReport?.issues.isEmpty == true, "Check Links finds the note and heading")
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
