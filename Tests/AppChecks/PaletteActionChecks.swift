#if APP_CHECKS
import AppKit
import SwiftUI

extension AppChecks {
    /// Runs the palette row with this id as ↩ would. False when the palette doesn't offer it.
    @discardableResult
    private static func runPaletteRow(_ palette: Palette, _ id: String) -> Bool {
        guard let index = palette.rows.firstIndex(where: { $0.id == id }) else { return false }
        palette.selected = index
        palette.submit()
        return true
    }

    /// The palette's Copy as Markdown, Copy Location, Copy Path, Reveal in Finder, Pin/Unpin This File and Export as
    /// Markdown Without Comments…: each shown only where its menu command would do something, and the copies the
    /// same as the Edit menu's.
    static func checkPaletteFileActions() {
        let board = NSPasteboard.withUniqueName()
        let general = Palette.pasteboard
        Palette.pasteboard = board
        defer { Palette.pasteboard = general; board.releaseGlobally() }
        let page = Page("# Top\n\nIntro with **bold** words.\n\n## Set up\n\n- one\n- two\n")
        let controller = page.controller
        var space = Workspace()
        let workspace = Binding(get: { space }, set: { space = $0 })
        func palette() -> Palette { Palette(page: controller, workspace: workspace) }
        func ids() -> Set<String> { Set(palette().rows.map(\.id)) }
        func select(_ from: String, through to: String) {
            let text = page.view.string as NSString
            let start = text.range(of: from).location, end = NSMaxRange(text.range(of: to))
            page.view.setSelectedRange(NSRange(location: start, length: end - start))
        }
        func caret(at needle: String) {
            page.view.setSelectedRange(NSRange(location: (page.view.string as NSString).range(of: needle).location, length: 0))
        }

        caret(at: "Intro")
        let untitled = ids()
        expect(untitled.contains("htmlExport"), "an unsaved Markdown page offers HTML export")
        expect(untitled.isDisjoint(with: ["copyMarkdown", "copyLocation", "copyPath", "reveal", "pin"]) && untitled.contains("exportClean"),
               "an Untitled page with nothing selected offers none of the copies, Reveal or Pin, and does offer the export",
               "\(untitled.sorted())")

        select("bold", through: "words")
        expect(runPaletteRow(palette(), "copyMarkdown") && board.string(forType: .string) == "**bold** words",
               "Copy as Markdown with words selected copies them as Markdown", board.string(forType: .string) ?? "nil")

        let folder = URL(fileURLWithPath: "/tmp/hashbrown-palette-actions")
        let file = folder.appendingPathComponent("docs/notes.md")
        controller.fileURL = file
        controller.workspaceFolders = [folder]
        caret(at: "Intro")
        expect(!ids().contains("copyMarkdown"), "with only a caret there's no selection to copy as Markdown")
        expect(runPaletteRow(palette(), "copyLocation") && board.string(forType: .string) == "docs/notes.md:3 — Top",
               "Copy Location copies where the caret is, as the Edit menu's does", board.string(forType: .string) ?? "nil")
        expect(runPaletteRow(palette(), "copyPath") && board.string(forType: .string) == file.path,
               "Copy Path copies the file's path", board.string(forType: .string) ?? "nil")
        expect(ids().contains("reveal"), "a page with a file offers Reveal in Finder")

        let pin = palette().rows.first { $0.id == "pin" }
        expect(pin?.title == "Pin This File" && runPaletteRow(palette(), "pin") && space.isPinned(file),
               "Pin This File pins it to the window's sidebar, though no folder there holds it", "\(space.pinned)")
        let unpin = palette().rows.first { $0.id == "pin" }
        expect(unpin?.title == "Unpin This File" && runPaletteRow(palette(), "pin") && !space.isPinned(file),
               "and then it's Unpin This File, which takes it out again", "\(space.pinned)")
        expect(page.saved.isEmpty, "none of them changes the document")

        let json = Page("")
        json.controller.load(text: "{\"a\": 1}\n", filename: "data.json", url: nil)
        let jsonIDs = Set(Palette(page: json.controller, workspace: .constant(Workspace())).rows.map(\.id))
        expect(jsonIDs.isDisjoint(with: ["copyMarkdown", "copyLocation", "exportClean", "htmlExport"]),
               "a JSON page offers neither the Markdown copies nor the export", "\(jsonIDs.sorted())")
    }

    /// The palette's New File…, New Folder… and New from Template…: in the open file's folder when the window's
    /// folders list it, else the first folder added, and the row says which; after the dialog, the folders on the
    /// way unfold and the file opens as the sidebar's would.
    static func checkPaletteNewFileActions() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("hashbrown-palette-new-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        let notes = root.appendingPathComponent("notes", isDirectory: true), other = root.appendingPathComponent("other", isDirectory: true)
        let drafts = notes.appendingPathComponent("drafts", isDirectory: true), templates = root.appendingPathComponent("templates", isDirectory: true)
        for folder in [drafts, other, templates] { try? fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: root) }
        try? "# Meeting\n".write(to: templates.appendingPathComponent("Meeting.md"), atomically: true, encoding: .utf8)
        let app = AppState.shared
        let priorTemplates = app.templatesFolder
        defer { app.templatesFolder = priorTemplates }
        app.templatesFolder = nil

        let page = Page("Words.\n")
        var space = Workspace()
        let workspace = Binding(get: { space }, set: { space = $0 })
        func rows() -> [Palette.Row] { Palette(page: page.controller, workspace: workspace).rows }
        func detail(_ id: String) -> String { rows().first { $0.id == id }?.detail ?? "none" }

        expect(!rows().contains { ["newFile", "newFolder", "templates"].contains($0.id) },
               "a window with no folders offers neither New File… nor New Folder…")
        space.folders = [other, notes]
        expect(detail("newFile") == "in other" && detail("newFolder") == "in other",
               "an Untitled page makes them in the first folder added, and the row says so", detail("newFile"))
        page.controller.fileURL = drafts.appendingPathComponent("idea.md")
        expect(detail("newFile") == "in notes/drafts" && detail("newFolder") == "in notes/drafts",
               "a page in the window's folders makes them beside itself", detail("newFile"))
        space.hidden = [drafts]
        expect(detail("newFile") == "in other", "but not in a folder the sidebar hides", detail("newFile"))
        space.hidden = []
        page.controller.fileURL = root.appendingPathComponent("elsewhere.md")
        expect(detail("newFile") == "in other", "nor beside a file outside the window's folders", detail("newFile"))

        page.controller.fileURL = drafts.appendingPathComponent("idea.md")
        let empty = Palette(page: page.controller, workspace: workspace, start: .templates)
        expect(empty.rows.map(\.id) == ["templatesFolder"], "without a folder, offer to choose one")
        app.templatesFolder = templates
        let typed = Palette(page: page.controller, workspace: workspace)
        typed.query = "template"
        expect(typed.rows.first?.opens == .templates && typed.rows.first?.detail == "in notes/drafts",
               "New from Template names its destination before opening the list")
        typed.submit()
        expect(typed.step == .templates && typed.rows.last?.id == "templatesFolder", "the list includes choosing another folder")
        typed.query = "meet"
        expect(typed.rows.map(\.title) == ["Meeting"] && typed.rows.first?.detail == "in notes/drafts",
               "templates can be searched by name", "\(typed.rows.map(\.title))")

        // After the name dialog: what the sidebar does with the file it made.
        let oldOpen = SidebarOpen.openDocument
        var opened: [URL] = []
        SidebarOpen.openDocument = { url, done in opened.append(url); done(nil, nil) }
        defer { SidebarOpen.openDocument = oldOpen }
        page.controller.fileURL = nil
        guard let made = try? Workspace.create("drafts/deep/plan", in: notes) else { return expect(false, "the check's file is made") }
        Palette.openCreated(made, in: notes, page: page.controller, workspace: workspace)
        let way = [notes, drafts, drafts.appendingPathComponent("deep", isDirectory: true)]
        expect(way.allSatisfy { space.expanded.contains($0) } && opened == [made],
               "the folders on the way to the new file unfold and the file opens", "expanded \(space.expanded.map(\.lastPathComponent)), opened \(opened)")
    }

    /// The palette's Switch to “…” in This Window and Rename Workspace…: the window's sidebar takes the other saved
    /// workspace without asking when nothing unsaved would go, and Open Workspace stays for a window of its own.
    static func checkPaletteWorkspaceActions() {
        let app = AppState.shared
        let before = app.workspaces.compactMap(\.name)
        let names = ["Palette Actions A", "Palette Actions B"]
        var a = Workspace(), b = Workspace()
        a.name = names[0]
        a.folders = [URL(fileURLWithPath: "/tmp/hashbrown-palette-a", isDirectory: true)]
        b.name = names[1]
        b.folders = [URL(fileURLWithPath: "/tmp/hashbrown-palette-b", isDirectory: true)]
        app.saveWorkspace(a)
        app.saveWorkspace(b)
        defer { for name in names where !before.contains(name) { app.deleteWorkspace(named: name) } }

        let page = Page("Words.\n")
        var space = a
        let workspace = Binding(get: { space }, set: { space = $0 })
        func palette() -> Palette { Palette(page: page.controller, workspace: workspace) }
        let rows = palette().rows
        expect(rows.contains { $0.id == "switch " + names[1] && $0.title == "Switch to “\(names[1])” in This Window" }
               && !rows.contains { $0.id == "switch " + names[0] },
               "every other saved workspace can take this window's sidebar, the one it shows can't", "\(rows.map(\.title))")
        expect(rows.contains { $0.title == "Open Workspace “\(names[1])”" }, "Open Workspace still opens one in a window of its own")
        expect(rows.first { $0.id == "renameWorkspace" }?.detail == names[0], "Rename Workspace… is offered for the saved workspace shown")
        let typed = palette()
        typed.query = "switch workspace"
        expect(typed.rows.contains { $0.id == "switch " + names[1] }, "\"switch workspace\" finds it", "\(typed.rows.map(\.title))")

        expect(runPaletteRow(palette(), "switch " + names[1]) && space == b,
               "from a saved workspace it switches straight away", "\(String(describing: space.name))")
        space = Workspace()
        expect(!palette().rows.contains { $0.id == "renameWorkspace" }, "a window with no saved workspace has nothing to rename")
        expect(runPaletteRow(palette(), "switch " + names[0]) && space == a,
               "and a window with no folders switches without asking", "\(String(describing: space.name))")
    }

    /// The palette's Close Other Tabs and Move Tab to New Window: only with another tab beside this page's, and each
    /// does what the tab's own menu does.
    static func checkPaletteTabActions() {
        let page = Page("Words.\n")
        let windows = ["One", "Two", "Three"].map { title -> NSWindow in
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 400), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = title
            window.tabbingIdentifier = "hashbrown.checks.palette-tabs"
            return window
        }
        let first = windows[0]
        first.contentView = page.view
        defer {
            first.contentView = nil
            windows.forEach { $0.close() }
        }
        let tabs = WindowTabs()
        tabs.attach(first)
        func ids() -> Set<String> { Set(Palette(page: page.controller, workspace: .constant(Workspace())).rows.map(\.id)) }
        expect(ids().isDisjoint(with: ["closeOtherTabs", "moveTab"]), "a window on its own has no other tab to close or move it from")

        first.addTabbedWindow(windows[1], ordered: .above)
        windows[1].addTabbedWindow(windows[2], ordered: .above)
        first.tabGroup?.selectedWindow = first
        tabs.read()
        guard first.tabGroup?.windows.count == 3 else {
            return expect(false, "three windows off screen become tabs of one group", "\(first.tabGroup?.windows.count ?? 0)")
        }
        expect(ids().isSuperset(of: ["closeOtherTabs", "moveTab"]), "with other tabs beside it, both are offered", "\(ids().sorted())")
        runPaletteRow(Palette(page: page.controller, workspace: .constant(Workspace())), "moveTab")
        tabs.read()
        expect(windows[1].tabGroup?.windows.map(\.title) == ["Two", "Three"] && first.tabGroup?.windows.contains(windows[1]) != true,
               "Move Tab to New Window gives this tab a window of its own", "\(windows[1].tabGroup?.windows.map(\.title) ?? [])")
        expect(ids().isDisjoint(with: ["closeOtherTabs", "moveTab"]), "and then neither is offered", "\(ids().sorted())")

        windows[1].addTabbedWindow(first, ordered: .above)
        first.tabGroup?.selectedWindow = first
        tabs.read()
        runPaletteRow(Palette(page: page.controller, workspace: .constant(Workspace())), "closeOtherTabs")
        tabs.read()
        expect(first.tabGroup?.windows.contains { $0 !== first } != true && !windows[1].isVisible && !windows[2].isVisible,
               "Close Other Tabs closes every tab but this one", "\(first.tabGroup?.windows.map(\.title) ?? [])")
    }
}
#endif
