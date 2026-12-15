import AppKit
import SwiftUI

extension AppChecks {
    static func checkPaletteAliases() {
        let page = Page("# Notes\n\nTest.\n")
        let root = FileManager.default.homeDirectoryForCurrentUser
        let hidden = root.appendingPathComponent("build", isDirectory: true)
        try? FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        var space = Workspace()
        space.folders = [root]
        space.hidden = [hidden]
        let commands = Palette(page: page.controller, workspace: .constant(space))
        page.controller.tracked = true
        for (word, id) in [("history", "changes"), ("version", "changes"), ("git", "changes"),
                           ("compare", "compareVersion"), ("diff", "compareVersion"), ("margin", "margin"),
                           ("source", "beside"), ("preview", "beside"), ("check spelling", "spelling")] {
            commands.query = word
            expect(commands.rows.first?.id == id, "\(word) finds \(id) at the top level", "\(commands.rows.map(\.title))")
        }
        for (word, title) in [("json", "JSON Files"), ("html", "HTML Files"), ("hidden", "build")] {
            commands.query = word
            commands.submit()
            expect(commands.step == .sidebar && commands.rows[commands.selected].title == title,
                   "\(word) opens Show in Sidebar on \(title)")
            commands.back()
        }
        page.controller.tracked = false
        page.controller.localHistory = LocalHistory()
        commands.query = "history"
        expect(commands.rows.first?.title == "Local History", "untracked Markdown keeps local history")
        commands.query = "git"
        expect(!commands.rows.contains { $0.id == "changes" }, "Git does not name local history")
    }

    static func checkPaletteLookup() {
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent("Palette-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: root.appendingPathComponent("build"), withIntermediateDirectories: true)
            let folder = URL(fileURLWithPath: FolderScan.real(root), isDirectory: true)
            for i in 1...405 {
                try Data().write(to: folder.appendingPathComponent(String(format: "entry%03d.md", i)))
            }
            for name in ["config.json", "presentation.html", "build/unlisted.md"] {
                try Data("needle".utf8).write(to: folder.appendingPathComponent(name))
            }
            var space = Workspace()
            space.folders = [folder]
            space.hidden = [folder.appendingPathComponent("build", isDirectory: true)]
            space.includeJSON = true
            space.includeHTML = true
            let page = Page("# Notes\n\nTest.\n")
            func palette(_ step: Palette.Step) -> Palette {
                Palette(page: page.controller, workspace: .constant(space), start: step)
            }
            func wait(_ ready: () -> Bool) {
                let limit = Date().addingTimeInterval(8)
                while !ready(), Date() < limit { RunLoop.main.run(until: Date().addingTimeInterval(0.025)) }
            }

            let files = palette(.files)
            files.query = "entry405.md"
            wait { files.rows.first?.title == "entry405.md" }
            expect(files.rows.first?.title == "entry405.md", "the first scan finds an exact name beyond the 400 displayed files")
            files.query = ""
            expect(files.rows.count == 401 && files.rows.last?.id == "choose", "Open File caps the results and keeps Choose a File")
            for name in ["config.json", "presentation.html", "unlisted.md"] {
                files.query = name
                expect(files.rows.contains { $0.title == name } == (name != "unlisted.md"), "Open File respects sidebar visibility for \(name)")
            }
            let listing = FolderTrees.listing(json: true, html: true, hidden: space.hidden)
            let search = palette(.search)
            search.query = "needle"
            wait { !search.rows.isEmpty }
            expect(Set(search.rows.map(\.detail)) == ["config.json · line 1", "presentation.html · line 1"],
                   "content search includes enabled formats and skips hidden folders", "\(search.rows.map(\.detail))")
            expect(listing.scans[folder] == 1, "two palette searches and multiple queries share one sidebar scan")
            files.query = ""
            files.move(6)
            search.move(1)
            let chosenFile = files.rows[files.selected].id
            let chosenHit = search.rows[search.selected].id
            try Data("needle".utf8).write(to: folder.appendingPathComponent("added.md"))
            listing.scan(folder)
            wait { search.rows.count == 3 && files.rows.contains { $0.title == "added.md" } }
            expect(files.rows[files.selected].id == chosenFile, "a new file does not move the selection to another file",
                   "\(chosenFile) became \(files.rows[files.selected].id)")
            let hits = search.rows
            expect(hits.count == 3 && hits[search.selected].id == chosenHit,
                   "a refreshed content search keeps the selected match", "\(hits.map(\.id)) row \(search.selected)")
            search.query = "need"
            expect(search.rows.count == 3, "still-matching hits stay available while the next query runs")
            search.query = "needle"
            expect(search.rows.count == 3, "typing more of a match never blanks the list")
            search.query = "absent"
            expect(search.rows.isEmpty, "Return cannot open a stale hit for an unrelated search")
            expect(search.searchPending, "do not report no matches during the search")
            wait { !search.searchPending }
            expect(search.rows.isEmpty && !search.searchPending, "report no matches once the current search finishes")
            search.query = "needle"
            wait { !search.searchPending }
            search.query = ""
            expect(!search.searchPending && search.rows.isEmpty, "clearing the field cancels pending results")
            search.close()
            expect(listing.shown.contains(folder), "closing one search keeps the other listing")
            files.close()
            expect(!listing.shown.contains(folder), "the last search gives up its folder watch")

        } catch {
            expect(false, "create the palette lookup fixture", "\(error)")
        }
    }
}
