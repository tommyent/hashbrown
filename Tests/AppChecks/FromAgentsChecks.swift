#if APP_CHECKS
import AppKit
import SwiftUI

extension AppChecks {
    /// `hashbrown open` from agents: the files go to one From agents window as tabs, each tab with its agent's
    /// mark and model; a temporary file is copied and opens from its copy once it's gone; Mark Read closes the
    /// tab and a file changed since is unread again; at launch the unread ones come back as one window's tabs.
    static func checkFromAgents() {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: FolderScan.real(fm.homeDirectoryForCurrentUser), isDirectory: true)
        // A temporary folder, as agents' scratchpads are, and a project's, which gets no copy.
        let scratch = URL(fileURLWithPath: FolderScan.real(fm.temporaryDirectory), isDirectory: true)
            .appendingPathComponent("hashbrown-agents-\(UUID().uuidString)", isDirectory: true)
        let project = home.appendingPathComponent("Projects/desk/reports", isDirectory: true)
        let defaults = home.appendingPathComponent("Documents/Hashbrown", isDirectory: true)
        try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        try? fm.createDirectory(at: project, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratch) }
        let first = scratch.appendingPathComponent("plan.md")
        let second = scratch.appendingPathComponent("notes.md")
        let third = project.appendingPathComponent("REPORT.md")
        let plain = project.appendingPathComponent("plain.md")
        for file in [first, second, third, plain] { try? Data("# \(file.lastPathComponent)\n".utf8).write(to: file) }
        let lead = AgentSender(name: "hashbrown-lead", family: .claude, model: "Opus")
        let codex = AgentSender(name: "codex-test", family: .codex, model: "Sol")
        let agents = FromAgents.shared
        agents.reset()
        let oldFolder = AppState.shared.defaultFolder
        AppState.shared.defaultFolder = defaults
        AgentIcon.folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Resources/AgentIcons", isDirectory: true)

        // Each window as DocumentView makes it: a document, and a tabs model holding the sidebar it was handed.
        var models: [WindowTabs] = []
        var documents: [NSDocument] = []
        var windows: [NSWindow] = []
        var handed: [URL: WindowTabs.Sidebar] = [:]
        let oldOpen = SidebarOpen.openDocument
        defer {
            SidebarOpen.openDocument = oldOpen
            for document in documents { NSDocumentController.shared.removeDocument(document) }
            for window in windows { window.close() }
            agents.reset()
            AppState.shared.defaultFolder = oldFolder
        }
        func make(_ url: URL?, sidebar: WindowTabs.Sidebar?) -> NSWindow {
            let document = ReadingDocument()
            document.fileURL = url
            let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            document.addWindowController(NSWindowController(window: window))
            NSDocumentController.shared.addDocument(document)
            let model = WindowTabs()
            var kept = sidebar ?? WindowTabs.Sidebar()
            model.sidebar = (get: { kept }, set: { kept = $0 })
            model.attach(window)
            models.append(model)
            documents.append(document)
            windows.append(window)
            return window
        }
        SidebarOpen.openDocument = { url, done in
            let sidebar = SidebarOpen.take(url)
            handed[url] = sidebar
            let window = make(url, sidebar: sidebar)
            done(NSDocumentController.shared.document(for: window), nil)
        }
        func group(of url: URL) -> [NSWindow] {
            guard let window = NSDocumentController.shared.document(for: url)?.windowControllers.first?.window else { return [] }
            return window.tabGroup?.windows ?? [window]
        }

        // A file someone opened in Finder, before: its own window, with a page's icon on its tab.
        let finder = make(plain, sidebar: nil)
        // An agent opens that file with no From agents window yet: it comes forward in its own window, which
        // isn't made the From agents window, and no sidebar is left waiting for the file's next window.
        let desk = AgentSender(name: "desk", family: .other)
        agents.arrived(plain, from: desk)
        let plainWindows = NSDocumentController.shared.documents.filter { $0.fileURL == plain }.count
        let stale = SidebarOpen.handoff[plain]
        expect(plainWindows == 1 && handed[plain] == nil && stale == nil && WindowTabs.agentsWindow == nil,
               "a file already open, sent with no From agents window, comes forward in its own window and leaves no From agents sidebar for it",
               "documents \(plainWindows), handed \(String(describing: handed[plain])), left \(String(describing: stale)), agents window \(WindowTabs.agentsWindow != nil)")
        SidebarOpen.handoff[plain] = nil
        agents.reset()
        // A link to a file is opened as the file, as a sidebar pick is: AppKit can't read a document by its link.
        let linked = scratch.appendingPathComponent("linked.md")
        let link = scratch.appendingPathComponent("latest.md")
        try? Data("# Linked\n".utf8).write(to: linked)
        try? fm.createSymbolicLink(at: link, withDestinationURL: linked)
        SidebarOpen.openWindow(link, sidebar: WindowTabs.Sidebar(shown: true))
        expect(handed[linked.resolvingSymlinksInPath()] != nil && handed[link] == nil, "a window made for a link to a file opens the file",
               "file \(handed[linked.resolvingSymlinksInPath()] != nil), link \(handed[link] != nil)")
        agents.arrived(first, from: lead)
        agents.arrived(third, from: codex)
        agents.arrived(second, from: lead)
        let tabs = group(of: first)
        expect(tabs.count == 3 && Set(tabs) == Set([first, third, second].flatMap(group(of:))) && !tabs.contains(finder)
               && [first, second, third].allSatisfy { handed[$0]?.agents == true },
               "three files from two agents are three tabs of one From agents window, not the Finder file's",
               "tabs \(tabs.count), agents \([first, second, third].map { handed[$0]?.agents == true })")
        let window = tabs.first
        let model = window.flatMap { WindowTabs.models.object(forKey: $0) }
        model?.read()
        let senders = model?.tabs.map { $0.sender } ?? []
        expect(senders == [lead, codex, lead], "each tab knows who sent its file, in the order they came",
               "\(senders.map { $0?.name ?? "nil" })")
        let finderModel = WindowTabs.models.object(forKey: finder)
        finderModel?.read()
        expect(finderModel?.tabs.first?.sender == nil && finder.isRestorable && WindowTabs.agentsWindow.map(tabs.contains) == true,
               "the Finder file's tab keeps the page's icon, and its window is no From agents window")
        expect(tabs.allSatisfy { !$0.isRestorable && $0.tabbingIdentifier == FromAgents.tabbing },
               "macOS doesn't bring the From agents tabs back at launch, nor tab another file into them")
        expect(AgentIcon.image(.claude) != nil && AgentIcon.image(.codex) != nil && AgentIcon.image(.gemini) != nil
               && AgentIcon.image(.grok) != nil && AgentIcon.image(.other) == nil && AgentIcon.image(.claude)?.isTemplate == true,
               "Claude, Codex, Gemini and Grok have their marks, drawn in the tab's ink; any other has none")
        // Opened again: comes forward where it is, no fourth tab.
        agents.arrived(third, from: codex)
        expect(group(of: first).count == 3 && agents.records.count == 3 && agents.records.first?.path == third.path,
               "a file sent again comes forward and to the top of the list, without another tab")

        // The copies: the temporary files only, in the default folder, under the sender's name, with their own names.
        let leads = defaults.appendingPathComponent("From agents/hashbrown-lead", isDirectory: true)
        let firstCopy = leads.appendingPathComponent("plan.md")
        let secondCopy = leads.appendingPathComponent("notes.md")
        func copy(of url: URL) -> String? { agents.records.first { $0.path == url.path }?.copy }
        // (The checks' home is in the system's temporary folder, so their "project" is temporary too: the rule
        // that a project's file gets no copy is AgentFilesTests'.)
        let projectCopied = copy(of: third) != nil
        expect(fm.fileExists(atPath: firstCopy.path) && fm.fileExists(atPath: secondCopy.path)
               && copy(of: first) == firstCopy.path && copy(of: second) == secondCopy.path
               && projectCopied == AgentFiles.isTemporary(third.path),
               "a temporary file is copied into From agents/<sender>/ under its own name, a file elsewhere isn't",
               "copies \(String(describing: copy(of: first))) \(String(describing: copy(of: second))), project copied \(projectCopied)")
        // Where it came from is in the copy's metadata, as a download's is: Where from and the sender's tag.
        func label(_ url: URL) -> (froms: [String], tags: [String]) {
            let size = getxattr(url.path, AgentFiles.whereFroms, nil, 0, 0, 0)
            var data = Data(count: max(size, 0))
            if size > 0 { _ = data.withUnsafeMutableBytes { getxattr(url.path, AgentFiles.whereFroms, $0.baseAddress, size, 0, 0) } }
            let froms = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String] ?? []
            return (froms, (try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? [])
        }
        expect(label(firstCopy).froms == [first.path, "hashbrown-lead"] && label(firstCopy).tags == ["hashbrown-lead"],
               "a copy's Where from is its original's path and its sender, and its tag the sender's name",
               "\(label(firstCopy))")
        func wait(_ done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        // Read again from disk after the agent rewrote it: the copy follows.
        try? Data("# plan.md\n\nRewritten.\n".utf8).write(to: first)
        NotificationCenter.default.post(name: ReadRecord.changed, object: nil)
        wait { (try? String(contentsOf: firstCopy, encoding: .utf8))?.contains("Rewritten") == true }
        expect((try? String(contentsOf: firstCopy, encoding: .utf8))?.contains("Rewritten") == true
               && label(firstCopy).froms == [first.path, "hashbrown-lead"] && label(firstCopy).tags == ["hashbrown-lead"],
               "the copy follows the file when it's read again, still saying where it came from", "\(label(firstCopy))")

        // Mark Read: the page must show what's on disk; then its tab closes and it stays listed.
        wait { agents.stamps.count == 3 }
        let refused = agents.markRead(first, text: "# plan.md\n")
        expect(refused != nil && agents.records.first { $0.path == first.path }.map(agents.isUnread) == true,
               "a page that isn't the file on disk can't be marked read")
        let marked = agents.markRead(first, text: "# plan.md\n\nRewritten.\n")
        wait { agents.records.first { $0.path == first.path }.map(agents.isUnread) == false }
        expect(marked == nil && agents.records.first { $0.path == first.path }.map(agents.isUnread) == false
               && agents.records.count == 3 && !(windows.first { NSDocumentController.shared.document(for: $0)?.fileURL == first }?.isVisible ?? false)
               && NSDocumentController.shared.document(for: first)?.windowControllers.first?.window.map(WindowTabs.isAgents) != true,
               "Mark Read closes the file's tab and keeps it in the list, read")
        // Written again by its agent: unread again.
        Thread.sleep(forTimeInterval: 0.01)
        try? Data("# plan.md\n\nRewritten twice.\n".utf8).write(to: first)
        agents.refresh()
        wait { agents.records.first { $0.path == first.path }.map(agents.isUnread) == true }
        expect(agents.records.first { $0.path == first.path }.map(agents.isUnread) == true, "a file changed since it was marked is unread again")
        agents.markRead(first, text: "# plan.md\n\nRewritten twice.\n")
        wait { agents.records.first { $0.path == first.path }.map(agents.isUnread) == false }

        // A temporary file deleted after it came: shown from its copy, still read if it was.
        try? fm.removeItem(at: first)
        agents.refresh()
        let gone = agents.records.first { $0.path == first.path }
        wait { agents.stamps[first.path].map { abs($0 - (FromAgents.stamp(firstCopy.path) ?? 0)) < 0.001 } == true }
        expect(gone.flatMap(agents.shown) == firstCopy && gone.map(agents.isUnread) == false,
               "a temporary file that's gone opens from its copy, and keeps its read mark")

        // Started by an agent's link, with older files unread: the file the link names is in front, a new one, one
        // read before, and the oldest unread one alike. Files asked for together are ready in any order, as the app's
        // documents are: here the last one first.
        func quit() {
            for tab in windows where WindowTabs.isAgents(tab) { tab.performClose(nil) }
            for document in documents where document.fileURL != plain { NSDocumentController.shared.removeDocument(document) }
        }
        let openNow = SidebarOpen.openDocument
        var delay = 0.0
        SidebarOpen.openDocument = { url, done in
            delay -= 0.02
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1 + delay) { openNow(url, done) }
        }
        let fresh = scratch.appendingPathComponent("fresh.md")
        try? Data("# fresh.md\n".utf8).write(to: fresh)
        for (asked, what) in [(fresh, "a new file"), (fresh, "a file read before"), (second, "the oldest unread file")] {
            quit()
            delay = 0
            agents.startedFor = []
            agents.arrived(asked, from: codex)
            agents.openUnread()
            let order = [second, third].filter { $0 != asked } + [asked]
            wait { group(of: asked).count == order.count }
            finishQueuedWork()
            func file(_ window: NSWindow?) -> URL? { window.flatMap { NSDocumentController.shared.document(for: $0)?.fileURL } }
            let tabs = group(of: asked)
            let front = file(tabs.first?.tabGroup?.selectedWindow)
            expect(tabs.map(file) == order && front == asked, "started by an agent's link, the app has \(what) in front, after the older unread ones in order",
                   "tabs \(tabs.map { file($0)?.lastPathComponent ?? "none" }), front \(front?.lastPathComponent ?? "none")")
            if asked == fresh { agents.markRead(fresh, text: nil) }
        }
        SidebarOpen.openDocument = openNow
        agents.remove(agents.records.first { $0.path == fresh.path }!)

        // Launch: the windows close at quit; the unread ones come back as one window's tabs, the read one doesn't.
        quit()
        let opened = agents.openUnread()
        let back = group(of: second)
        expect(opened == 2 && back.count == 2 && Set(back) == Set(group(of: third))
               && NSDocumentController.shared.document(for: first) == nil && NSDocumentController.shared.document(for: firstCopy) == nil,
               "at launch the two unread files are the two tabs of one window; the read one stays in the list",
               "opened \(opened), tabs \(back.count)")

        // ⌃⌘Return over a page of the window is Mark Read, as its button says.
        let page = PageController()
        page.sourceText = "# notes.md\n"
        let host = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 60), styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        windows.append(host)
        host.contentView = NSHostingView(rootView: AgentStrip(page: page, current: second))
        host.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .control], timestamp: 0, windowNumber: host.windowNumber,
                                   context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
        let taken = key.map(host.performKeyEquivalent) ?? false
        wait { agents.records.first { $0.path == second.path }.map(agents.isUnread) == false }
        expect(taken && agents.records.first { $0.path == second.path }.map(agents.isUnread) == false
               && NSDocumentController.shared.document(for: second)?.windowControllers.first?.window.map(WindowTabs.isAgents) != true,
               "⌃⌘Return marks the page read and closes its tab", "key taken \(taken)")

        // Another file of that name from the same sender: Finder's number. The first, sent again, keeps its copy.
        let elsewhere = scratch.appendingPathComponent("other/notes.md")
        try? fm.createDirectory(at: elsewhere.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data("# other notes\n".utf8).write(to: elsewhere)
        agents.arrived(elsewhere, from: lead)
        try? Data("# notes.md\n\nSent again.\n".utf8).write(to: second)
        agents.arrived(second, from: lead)
        expect(copy(of: elsewhere) == leads.appendingPathComponent("notes 2.md").path && copy(of: second) == secondCopy.path
               && (try? String(contentsOf: secondCopy, encoding: .utf8)) == "# notes.md\n\nSent again.\n"
               && (try? String(contentsOf: leads.appendingPathComponent("notes 2.md"), encoding: .utf8)) == "# other notes\n"
               && label(leads.appendingPathComponent("notes 2.md")).froms == [elsewhere.path, "hashbrown-lead"],
               "a second file of one name is copied as “notes 2.md”; a file sent again writes over its own copy",
               "\(String(describing: copy(of: elsewhere))), \(String(describing: copy(of: second)))")

        // Rename Tab: an agent's file is named in Hashbrown only; any other file is renamed on disk, as before.
        if let document = NSDocumentController.shared.document(for: third) {
            try? WindowTabs.rename(document, to: "Codex findings")
        }
        let renamedTab = NSDocumentController.shared.document(for: third)?.windowControllers.first?.window
        let renamedModel = renamedTab.flatMap { WindowTabs.models.object(forKey: $0) }
        renamedModel?.read()
        let shownTitle = renamedModel?.tabs.first { $0.id == renamedTab?.windowNumber }?.title
        expect(agents.records.first { $0.path == third.path }?.shownName == "Codex findings" && fm.fileExists(atPath: third.path)
               && !fm.fileExists(atPath: project.appendingPathComponent("Codex findings.md").path) && shownTitle == "Codex findings"
               && WindowTabs.renameHint(third).contains("keeps its own"),
               "Rename Tab on an agent's file changes the name its tab and row show, never the file",
               "tab \(String(describing: shownTitle)), file there \(fm.fileExists(atPath: third.path))")
        if let document = NSDocumentController.shared.document(for: plain) {
            try? WindowTabs.rename(document, to: "plain renamed")
        }
        let moved = project.appendingPathComponent("plain renamed.md")
        expect(fm.fileExists(atPath: moved.path) && !fm.fileExists(atPath: plain.path) && NSDocumentController.shared.document(for: moved) != nil
               && WindowTabs.renameHint(moved) == "This also renames the file on disk.",
               "Rename Tab on any other file renames it on disk, and says so")

        // A page never saved: its Save panel starts in the default folder, whichever folder the panel was in last.
        // A saved file's Save As starts where AppKit puts it.
        _ = NSDocument.startSavesInDefaultFolder
        func start(_ document: NSDocument) -> String? {
            let panel = NSSavePanel()
            panel.directoryURL = scratch
            _ = document.prepareSavePanel(panel)
            return panel.directoryURL.map(FolderScan.real)
        }
        let untitled = ReadingDocument()
        let saved = ReadingDocument()
        saved.fileURL = moved
        let starts = (start(untitled), start(saved))
        expect(starts.0 == FolderScan.real(defaults) && starts.1 == FolderScan.real(scratch),
               "a new page's Save panel starts in the default folder; a saved file's doesn't", "\(starts)")

        // A narrow From agents window, its sidebar open, has room for a few tabs (the owner saw three): the others
        // are in the row, which scrolls, and a tab opened (⌃Tab, the sidebar) is brought into view.
        func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
            guard let view else { return [] }
            return ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
        }
        // The bar's width in the window at a width, the From agents sidebar open, as DocumentView lays it out.
        let narrowFile = scratch.appendingPathComponent("narrow.md")
        func barWidth(_ width: CGFloat?) -> (window: CGFloat, bar: CGFloat) {
            SidebarOpen.handoff[narrowFile] = WindowTabs.Sidebar(shown: true, agents: true)
            let measure = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 1200, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            measure.isReleasedWhenClosed = false
            let measuring = NSHostingController(rootView: DocumentView(document: .constant(HashbrownDocument(text: "# Narrow\n")), fileURL: narrowFile))
            measure.contentViewController = measuring
            measure.contentView?.layoutSubtreeIfNeeded()
            finishQueuedWork()
            // Unnamed, the least width SwiftUI lays the window out at: the sidebar at its narrowest beside the page at its least.
            let wide = width ?? measuring.sizeThatFits(in: NSSize(width: 1, height: 700)).width
            measure.setContentSize(NSSize(width: wide, height: 700))
            measure.contentView?.layoutSubtreeIfNeeded()
            finishQueuedWork()
            let bar = views(TabsHook.self, in: measure.contentView).first { !$0.row }?.bounds.width ?? 0
            measure.contentViewController = nil
            measure.close()
            return (wide, bar)
        }
        let narrowest = barWidth(nil)
        // As the agents' windows opened on the owner's Mac: 820 points wide (`probes/windows.swift`).
        let atOpening = barWidth(820)
        for index in 1...5 {
            let more = scratch.appendingPathComponent("tab-\(index).md")
            try? Data("# Tab \(index)\n".utf8).write(to: more)
            if group(of: third).count < 5 { agents.arrived(more, from: codex) }
        }
        let five = group(of: third)
        let tabbed = five.first?.tabGroup
        let ends = [five.first, five.last].compactMap { $0 }
        func row(_ window: NSWindow?) -> NSScrollView? { views(NSScrollView.self, in: window?.contentView).first }
        // The row at a bar's width: what it shows, how long it is, where it is with the first tab open, then the fifth.
        func scroll(bar: CGFloat) -> (seen: CGFloat, whole: CGFloat, start: CGFloat, fifth: CGFloat) {
            for window in ends {
                guard let model = WindowTabs.models.object(forKey: window) else { continue }
                window.contentView = NSHostingView(rootView: TabStrip(theme: .paper, tabs: model).frame(width: bar, height: 52))
            }
            func settle() {
                for _ in 0..<6 {
                    five.forEach { WindowTabs.models.object(forKey: $0)?.read() }
                    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                    ends.forEach { $0.layoutIfNeeded() }
                }
            }
            tabbed?.selectedWindow = five.first
            settle()
            let seen = row(five.first)?.contentView.bounds.width ?? 0
            let whole = row(five.first)?.documentView?.frame.width ?? 0
            let start = row(five.first)?.contentView.bounds.minX ?? -1
            tabbed?.selectedWindow = five.last
            settle()
            return (seen, whole, start, row(five.last)?.contentView.bounds.minX ?? -1)
        }
        // The fifth tab's place in the row: four tabs and their four dividers before it.
        let fifth = 4 * (TabStrip.narrowest + 1)
        let wide = scroll(bar: atOpening.bar)
        expect(five.count == 5 && wide.seen < wide.whole && abs(wide.start) < 1 && wide.fifth > 0
               && fifth >= wide.fifth - 1 && fifth + TabStrip.narrowest <= wide.fifth + wide.seen + 1,
               "five tabs in a From agents window 820 points wide scroll in the row, and the fifth, opened, comes into view whole",
               "bar \(atOpening.bar), row shows \(wide.seen) of \(wide.whole), scrolled \(wide.start) then \(wide.fifth), tabs \(five.count)")
        let least = scroll(bar: narrowest.bar)
        expect(five.count == 5 && least.seen < least.whole && abs(least.fifth - fifth) < 1,
               "at the window's least width the row scrolls too, and the fifth tab, opened, is where the row starts",
               "window \(narrowest.window), bar \(narrowest.bar), row shows \(least.seen) of \(least.whole), scrolled to \(least.fifth)")

        // Window › From Agents: every file read and the window closed, the item opens it with the newest file and
        // its list; open, it's brought forward and nothing more is opened; with no file left, it has nothing to do.
        for record in agents.records { if let shown = agents.shown(record) { _ = agents.markRead(shown, text: nil) } }
        for window in windows where WindowTabs.isAgents(window) { window.performClose(nil) }
        for document in NSDocumentController.shared.documents where agents.record(for: document.fileURL) != nil {
            NSDocumentController.shared.removeDocument(document)
        }
        wait { agents.records.allSatisfy { !agents.isUnread($0) } && agents.hasFiles }
        let newest = agents.records.lazy.compactMap(agents.shown).first
        let closedBefore = WindowTabs.agentsWindow == nil && agents.records.allSatisfy { !agents.isUnread($0) }
        handed = [:]
        let shownFromMenu = agents.showWindow()
        let reopened = WindowTabs.agentsWindow
        expect(closedBefore && shownFromMenu && newest != nil && reopened != nil
               && newest.map { handed[$0]?.agents == true && handed[$0]?.shown == true } == true
               && reopened.flatMap { NSDocumentController.shared.document(for: $0)?.fileURL } == newest,
               "Window › From Agents, every file read and the window closed, opens it with the newest file and its list",
               "closed before \(closedBefore), shown \(shownFromMenu), newest \(String(describing: newest?.lastPathComponent)), window \(reopened != nil), handed \(newest.flatMap { handed[$0] }.map { "\($0.agents) \($0.shown)" } ?? "nil")")
        let documentsBefore = NSDocumentController.shared.documents.count
        let again = agents.showWindow()
        expect(again && NSDocumentController.shared.documents.count == documentsBefore && WindowTabs.agentsWindow == reopened,
               "with the window open, the item brings it forward and opens nothing more")
        func closeAgents() {
            for window in windows where WindowTabs.isAgents(window) { window.performClose(nil) }
            for document in NSDocumentController.shared.documents where agents.record(for: document.fileURL) != nil {
                NSDocumentController.shared.removeDocument(document)
            }
        }
        closeAgents()
        // The newest file is open in a window of its own: that one has no list, so the item opens another file.
        let ordinary = newest.map { make($0, sidebar: nil) }
        let listed = agents.showWindow()
        let another = WindowTabs.agentsWindow.flatMap { NSDocumentController.shared.document(for: $0)?.fileURL }
        expect(listed && ordinary != nil && another != nil && another != newest && !WindowTabs.isAgents(ordinary),
               "Window › From Agents, its newest file open in an ordinary window, opens the list with another file",
               "shown \(listed), newest \(String(describing: newest?.lastPathComponent)), in the list's window \(String(describing: another?.lastPathComponent))")
        ordinary?.performClose(nil)
        closeAgents()
        let target = linked.resolvingSymlinksInPath()
        let linkedOrdinary = make(target, sidebar: nil)
        agents.arrived(link, from: lead)
        _ = agents.markRead(link, text: nil)
        let linkedWasOpenElsewhere = WindowTabs.agentsWindow == nil
            && NSDocumentController.shared.document(for: linkedOrdinary)?.fileURL == target
        let listedBesideLink = agents.showWindow()
        expect(linkedWasOpenElsewhere && listedBesideLink && WindowTabs.agentsWindow != nil,
               "Window › From Agents, the newest file linked to an ordinary tab, opens the list with another file",
               "linked tab was open elsewhere \(linkedWasOpenElsewhere), list opened \(WindowTabs.agentsWindow != nil)")
        linkedOrdinary.performClose(nil)
        closeAgents()
        agents.reset()
        expect(!agents.hasFiles && WindowTabs.agentsWindow == nil && !agents.showWindow(),
               "with no file from agents and the window closed, the item has nothing to open (it's disabled)")
        _ = models
    }

    /// Send to Agent: the line's words from the file as saved (open comments, "edited", the file the agent can
    /// read, the owner's words), sent only to a pane where an agent runs with nothing typed in its input; each
    /// refusal sends nothing; no button without `rex`. Rex is a stand-in here: no real pane is touched.
    static func checkSendToAgent() {
        let fm = FileManager.default
        let scratch = URL(fileURLWithPath: FolderScan.real(fm.temporaryDirectory), isDirectory: true)
            .appendingPathComponent("hashbrown-send-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        let file = scratch.appendingPathComponent("plan.md")
        let agentText = "# Plan\n\nShip on Friday.\n\nThen rest.\n"
        try? Data(agentText.utf8).write(to: file)
        let agents = FromAgents.shared
        let oldOpen = SidebarOpen.openDocument
        let oldFolder = AppState.shared.defaultFolder
        let oldPath = Rex.path
        let oldRun = Rex.run
        defer {
            SidebarOpen.openDocument = oldOpen
            AppState.shared.defaultFolder = oldFolder
            Rex.path = oldPath
            Rex.run = oldRun
            agents.reset()
            try? fm.removeItem(at: scratch)
        }
        _ = NSDocument.recordsAgentSaves
        SidebarOpen.openDocument = { _, done in done(nil, nil) }
        AppState.shared.defaultFolder = scratch.appendingPathComponent("Default", isDirectory: true)
        agents.reset()
        let pane = "block:01a28637-21ce-7e7a-a9c5-56d558826b25"
        let sender = AgentSender(name: "hb-send-test", family: .claude, model: "Opus")
        agents.arrived(file, from: sender, pane: pane)
        func record() -> AgentRecord? { agents.records.first { $0.path == file.path } }

        // The stand-in: what Rex answers for an agent at rest with an empty input, unless a case changes it.
        let claudeStatus = #"{"records":[{"state":"idle","app":"claude-code","owner":{"pid":4242,"name":"claude"}}]}"#
        let claudeProcess = #"{"foreground":{"pid":4242,"name":"claude","argv0":"claude"}}"#
        let rule = "\u{1B}[0m\u{1B}[38;2;136;136;136m────────────\u{1B}[0m"
        var status: (Int32, String)? = (0, claudeStatus)
        var process = claudeProcess
        var promptRow = "❯\u{A0}\u{1B}[0m\u{1B}[2mTry \"refactor <filepath>\"\u{1B}[0m"
        var calls: [[String]] = []
        var holdDelivery = false
        func json(_ object: Any) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data() }
        Rex.path = "/stand-in/rex"
        Rex.run = { @MainActor arguments in
            calls.append(arguments)
            if arguments.contains("program_status") { return status.map { ($0.0, Data($0.1.utf8)) } }
            if arguments.contains("process") { return (0, Data(process.utf8)) }
            if arguments.contains("format") {
                let vt = arguments.last?.contains("\"vt\"") == true
                return (0, json(["content": vt ? ["header", promptRow, rule].joined(separator: "\r\n") : "header\n❯ "]))
            }
            if arguments.first == "block", arguments.contains("ls") { return (0, json(["blocks": [["block_id": pane, "label": "hb-send-test", "flavor": "com.superlogical.terminal.shell"]]])) }
            if arguments.first == "ls" { return (0, json(["sessions": [["session_id": "session:1"]]])) }
            if arguments.contains("title") { return (0, json(["title": "claude"])) }
            if arguments.first == "send" {
                while holdDelivery { try? await Task.sleep(for: .milliseconds(10)) }
                return (0, Data())
            }
            return nil
        }
        let chats = AgentChats.shared
        let selected = PaneAgent(id: pane, name: "hb-send-test", family: .claude, state: "idle", folder: "", pid: 4242)
        var other = selected
        other.id = "block:other"
        func send(_ note: String = "", document: NSDocument? = nil, about: URL? = nil, to recipient: PaneAgent? = nil) -> (line: String?, sent: Rex.Sent) {
            calls = []
            var result: (line: String?, sent: Rex.Sent)?
            Task { @MainActor in result = await chats.send(note, about: about ?? file, document: document, to: recipient ?? selected) }
            let end = Date().addingTimeInterval(10)
            while result == nil, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            return result ?? (nil, .refused("timed out"))
        }
        var sentLine: String? { calls.last.flatMap { $0.first == "send" ? $0.last : nil } }
        let quoted = AgentFiles.shellQuoted(file.path), command = AgentChats.command
        let answer = " (I'm reading in Hashbrown, not here. Answer with: \(command) chat \(quoted) --reply '<your answer>')"

        // The button: only with rex here and a pane on record.
        let offered = record().map(FromAgents.canSend) == true
        Rex.path = nil
        let withoutRex = record().map(FromAgents.canSend) == true
        Rex.path = "/stand-in/rex"
        var paneless = record()!
        paneless.pane = nil
        expect(offered && !withoutRex && !FromAgents.canSend(paneless),
               "the strip offers the chat for a file from a Rex pane, and not at all without rex on this Mac or without a pane")
        var listed: [PaneAgent]?
        Task { @MainActor in listed = await Rex.agents() ?? [] }
        let listEnd = Date().addingTimeInterval(5)
        while listed == nil, Date() < listEnd { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        expect(listed == [selected],
               "the chat lists the agents in Rex's panes, under their pane's name", "\(String(describing: listed))")
        expect(chats.pane(file) == pane, "the chat about an agent's file starts with the pane it came from", "\(String(describing: chats.pane(file)))")

        // Nothing on the file and nothing to say: nothing is sent, and Rex isn't asked.
        let nothing = send()
        expect(nothing.line == nil && nothing.sent != .sent && calls.isEmpty, "with no comments, no edits and no words of one's own, nothing is sent",
               "\(nothing), calls \(calls)")
        let forwarded = send(to: other)
        expect(forwarded.sent == .sent && sentLine == "Please read plan.md: \(quoted)." + answer
               && chats.messages(file).last?.text == "Read this page.",
               "a file from one agent can be sent without typing to a different pane", "\(forwarded), calls \(calls)")

        // The owner comments in Hashbrown, which saves: one comment, no edit.
        var text = MarkdownComments.add(in: agentText, range: agentText.range(of: "Friday")!, text: "Why Friday?", author: NSUserName()).text
        try? Data(text.utf8).write(to: file)
        agents.savedHere(file)
        let one = send()
        expect(one.sent == .sent && sentLine == "I left 1 comment on plan.md in Hashbrown. Read it with `\(command) comments \(quoted) --json`, reply with --reply, and re-read the file." + answer
               && calls.last?.prefix(6) == ["send", "--submit", "-s", pane, "-b", pane],
               "a comment, no edit: the line counts it, says nothing of edits, and is submitted in the sender's pane",
               "\(one), sent \(String(describing: sentLine)), calls \(calls)")
        // A second comment and an edit to the words, saved by Hashbrown; the owner's own line after.
        text = MarkdownComments.add(in: text, range: text.range(of: "rest")!, text: "How long?", author: NSUserName()).text
        text = text.replacingOccurrences(of: "Ship on", with: "Ship it on")
        try? Data(text.utf8).write(to: file)
        agents.savedHere(file)
        let two = send("Start with the second.")
        expect(two.sent == .sent && sentLine == "I left 2 comments on plan.md and edited it in Hashbrown. Read them with `\(command) comments \(quoted) --json`, reply on each with --reply, and re-read the file. Start with the second." + answer,
               "two comments and an edit: what's new, the person's words, then how to answer", "\(String(describing: sentLine))")
        // The agent replies and rewrites the file; Hashbrown reads it again: no longer edited.
        text = MarkdownComments.reply(in: text, id: MarkdownComments.comments(in: text)[0].id, text: "Fridays ship.", author: "claude")!
        Thread.sleep(forTimeInterval: 0.01)
        try? Data(text.utf8).write(to: file)
        agents.seen(file, text: text)
        _ = send()
        expect(sentLine?.hasPrefix("I left 2 comments on plan.md in Hashbrown.") == true, "once the agent wrote the file again, the owner's earlier edit isn't news",
               "\(String(describing: sentLine))")

        // Hashbrown's own save, when the page has edits: the file is saved, then the line is made from it.
        let saving = SavingDocument()
        saving.fileURL = file
        saving.fileType = "net.daringfireball.markdown"
        saving.fileModificationDate = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        saving.text = text.replacingOccurrences(of: "# Plan", with: "# The plan")
        saving.updateChangeCount(.changeDone)
        let editedBefore = saving.isDocumentEdited
        let viaSave = send(document: saving)
        let onDisk = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        expect(viaSave.sent == .sent && onDisk.contains("# The plan") && !saving.isDocumentEdited
               && sentLine?.contains("and edited it") == true
               && record()?.saved.map { abs($0 - (FromAgents.stamp(file.path) ?? 0)) < 0.001 } == true,
               "Send saves the edited page first, makes the line from the file as saved, and the save is known as Hashbrown's own",
               "edited before \(editedBefore), \(viaSave), on disk \(onDisk.contains("# The plan")), saved \(String(describing: record()?.saved)), line \(String(describing: sentLine))")

        let again = send()
        expect(again.sent != .sent && calls.isEmpty, "sent once: with nothing new on the file and no words, nothing goes a second time", "\(again), calls \(calls)")
        let before = chats.messages(file).count

        // Each refusal: said, nothing sent, the line kept to copy.
        func refused(_ label: String, contains words: String, setUp: () -> Void) {
            status = (0, claudeStatus)
            process = claudeProcess
            promptRow = "❯\u{A0}"
            setUp()
            let result = send("Look again.")
            let why: String
            if case .refused(let text) = result.sent { why = text } else { why = "sent" }
            expect(why.contains(words) && !calls.contains { $0.first == "send" } && result.line?.contains("Look again.") == true && chats.messages(file).count == before,
                   label, "\(why), calls \(calls.map { $0.joined(separator: " ") })")
        }
        refused("the pane gone: said, the line offered to copy, nothing typed", contains: "pane is gone") { status = (3, "") }
        refused("no agent in the pane, a shell at its prompt: said, nothing typed", contains: "No agent") {
            status = (0, #"{"records":[]}"#); process = #"{"foreground":{"pid":77,"name":"zsh","argv0":"-zsh"}}"#
        }
        refused("an agent's record left behind after it exited: no agent, nothing typed", contains: "No agent") {
            status = (0, #"{"records":[{"state":"done","app":"claude-code","owner":{"pid":4242,"name":"claude"}}]}"#)
            process = #"{"foreground":{"pid":77,"name":"zsh","argv0":"-zsh"}}"#
        }
        refused("the agent waiting on a question: said, nothing typed", contains: "waiting on an answer") {
            status = (0, #"{"records":[{"state":"blocked","kind":"permission","app":"claude-code","owner":{"pid":4242,"name":"claude"}}]}"#)
        }
        refused("a different agent took over the selected pane: nothing typed", contains: "changed") {
            status = (0, claudeStatus.replacingOccurrences(of: "4242", with: "4243"))
            process = claudeProcess.replacingOccurrences(of: "4242", with: "4243")
        }
        refused("text waiting in the agent's input: said, nothing typed", contains: "text waiting") { promptRow = "❯\u{A0}half a thought" }
        refused("an input box it can't read: nothing typed", contains: "couldn’t find the agent’s input box") { promptRow = "Do you want to proceed?" }
        refused("Rex not answering: said, nothing typed", contains: "didn’t answer") { status = nil }
        refused("no rex on this Mac: nothing typed", contains: "isn’t on this Mac") { Rex.path = nil }
        Rex.path = "/stand-in/rex"

        // The original gone: the line names its copy, the file the agent can still read.
        let copy = record()?.copy
        try? fm.removeItem(at: file)
        agents.refresh()
        _ = send("Look again.")
        expect(copy != nil && sentLine == "About plan.md in Hashbrown (\(AgentFiles.shellQuoted(copy ?? "-"))): Look again." + answer,
               "with its original gone, the line points the agent at the copy, and its answer still comes to the same chat",
               "copy \(String(describing: copy)), line \(String(describing: sentLine))")

        // An agent's answer, written by another process: it comes in at once, new until it's seen.
        func answered(_ url: URL, _ text: String) {
            let path = AgentChat.path(url)
            try? AgentChat.append(ChatMessage(sender: AgentSender(name: "claude", family: .claude), text: text), to: path)
            DistributedNotificationCenter.default().postNotificationName(AgentChat.answered, object: path, userInfo: nil, deliverImmediately: true)
            let end = Date().addingTimeInterval(5)
            while chats.messages(url).last?.text != text, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        }
        // A file no agent sent.
        let own = scratch.appendingPathComponent("own notes.md")
        try? Data("# Notes\n\nOne.\n".utf8).write(to: own)
        _ = send("What is missing?", about: own)
        let ownQuoted = AgentFiles.shellQuoted(own.path)
        let ownAnswer = " (I'm reading in Hashbrown, not here. Answer with: \(command) chat \(ownQuoted) --reply '<your answer>')"
        expect(sentLine == "About own notes.md in Hashbrown (\(ownQuoted)): What is missing?" + ownAnswer && chats.pane(own) == pane,
               "a file no agent sent goes to the pane picked, which its chat keeps", "\(String(describing: sentLine))")
        answered(own, "A two.")
        let new = chats.unread(own)
        chats.markRead(own)
        expect(chats.messages(own).map(\.text) == ["What is missing?", "A two."] && new == 1 && chats.unread(own) == 0,
               "an agent's answer comes into the open app, and is new until it's seen", "\(chats.messages(own).map(\.text)), new \(new), then \(chats.unread(own))")
        try? Data("# Notes\n\nOne.\n\nTwo.\n".utf8).write(to: own)
        _ = send("Now?", about: own)
        expect(sentLine == "About own notes.md in Hashbrown (\(ownQuoted)): Now? The file changed since my last message, so re-read it." + ownAnswer,
               "a file changed since the last message: the agent is told to read it again", "\(String(describing: sentLine))")
        // An empty message about a file no agent sent asks for it to be read: once, and again when it has changed.
        let unsaid = scratch.appendingPathComponent("unsaid.md")
        try? Data("# Unsaid\n".utf8).write(to: unsaid)
        let unsaidAnswer = " (I'm reading in Hashbrown, not here. Answer with: \(command) chat \(AgentFiles.shellQuoted(unsaid.path)) --reply '<your answer>')"
        let please = send(about: unsaid)
        expect(please.sent == .sent && sentLine == "Please read unsaid.md: \(AgentFiles.shellQuoted(unsaid.path))." + unsaidAnswer
               && chats.messages(unsaid).map(\.text) == ["Read this page."],
               "Send with nothing written, about a file no agent sent: the agent is asked to read it", "\(please), sent \(String(describing: sentLine)), kept \(chats.messages(unsaid).map(\.text))")
        let twice = send(about: unsaid)
        expect(twice.line == nil && twice.sent != .sent && calls.isEmpty, "and isn't asked again while it's the same", "\(twice), calls \(calls)")
        let firstForOther = send(about: unsaid, to: other)
        expect(firstForOther.sent == .sent && calls.last?.prefix(6) == ["send", "--submit", "-s", other.id, "-b", other.id]
               && sentLine == "Please read unsaid.md: \(AgentFiles.shellQuoted(unsaid.path))." + unsaidAnswer,
               "a different pane is asked to read the same file", "\(firstForOther), calls \(calls)")
        expect(send(about: unsaid).sent != .sent && calls.isEmpty, "the first pane still knows this version of the file")
        try? Data("# Unsaid\n\nMore.\n".utf8).write(to: unsaid)
        _ = send(about: unsaid)
        expect(sentLine == "Please read unsaid.md: \(AgentFiles.shellQuoted(unsaid.path)). The file changed since my last message, so re-read it." + unsaidAnswer,
               "but is once it has changed", "\(String(describing: sentLine))")
        let renamed = scratch.appendingPathComponent("renamed.md")
        try? fm.moveItem(at: own, to: renamed)
        chats.moved(from: own, to: renamed)
        expect(chats.messages(renamed).count == 3 && AgentChat.messages(AgentChat.path(own)).isEmpty, "a renamed file keeps its chat", "\(chats.messages(renamed).count)")
        // The agent answers at the name it was given, also after a second new name and one back to the first.
        let second = scratch.appendingPathComponent("renamed twice.md")
        func rename(_ from: URL, _ to: URL) {
            try? fm.moveItem(at: from, to: to)
            chats.moved(from: from, to: to)
        }
        let afterOne = AgentChat.current(AgentChat.path(own)) == AgentChat.path(renamed)
        rename(renamed, second)
        let afterTwo = [own, renamed].allSatisfy { AgentChat.current(AgentChat.path($0)) == AgentChat.path(second) }
        rename(second, own)
        let back = [own, renamed, second].allSatisfy { AgentChat.current(AgentChat.path($0)) == AgentChat.path(own) }
        rename(own, renamed)
        let never = AgentChat.path(scratch.appendingPathComponent("never.md"))
        expect(afterOne && afterTwo && back && AgentChat.current(AgentChat.path(second)) == AgentChat.path(renamed) && AgentChat.current(never) == never,
               "an answer to a renamed file's old name finds its chat", "one \(afterOne), two \(afterTwo), back \(back)")

        // The panel and the pill's button.
        let page = PageController()
        page.load(text: "# Notes\n", filename: "renamed.md", url: renamed)
        page.toggleChat()
        let opened = page.showChat
        page.toggleSpellingReview()
        expect(opened && !page.showChat && page.showSpellingReview, "the spelling review takes the chat's place", "opened \(opened), chat \(page.showChat)")
        page.toggleChat()
        expect(page.showChat && !page.showSpellingReview, "and the chat the spelling review's")
        let offeredInPill = ViewPill.Shown(page).chat
        Rex.path = nil
        expect(offeredInPill == true && ViewPill.Shown(page).chat == nil, "without rex on this Mac the pill has no chat button")
        Rex.path = "/stand-in/rex"
        // Shift-Return in the message box, typed into the panel in a window that's never shown.
        let hosting = NSHostingView(rootView: AgentChatPanel(page: page, fileURL: renamed).frame(width: 300, height: 400))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        func turn() { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        func box(_ view: NSView) -> NSTextField? { (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap(box).first }
        func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return }
            NSApp.postEvent(event, atStart: false)
            while let next = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05), inMode: .default, dequeue: true) {
                if next.type == .keyDown { window.sendEvent(next) } else { NSApp.sendEvent(next) }
            }
            turn()
        }
        let found = Date().addingTimeInterval(5)
        while box(hosting) == nil, Date() < found { turn() }
        if let box = box(hosting) { window.makeFirstResponder(box) }
        turn()
        let sentBefore = chats.messages(renamed).count
        key("a", 0)
        key("\r", 36, .shift)
        key("b", 11)
        expect(chats.drafts[renamed.path] == "a\nb" && chats.messages(renamed).count == sentBefore, "Shift-Return in the message box is a new line, and sends nothing",
               "draft \(String(describing: chats.drafts[renamed.path])), messages \(sentBefore) then \(chats.messages(renamed).count)")
        calls = []
        holdDelivery = true
        key("\r", 36)
        let deliveryStarted = calls.contains { $0.first == "send" }
        key("c", 8)
        let whileSending = chats.drafts[renamed.path]
        holdDelivery = false
        let delivered = Date().addingTimeInterval(5)
        while chats.messages(renamed).count == sentBefore, Date() < delivered { turn() }
        turn()
        expect(deliveryStarted && whileSending?.hasSuffix("c") == true && chats.messages(renamed).last?.text == "a\nb"
               && chats.drafts[renamed.path] == whileSending, "finishing a send preserves newer typing in the message box",
               "started \(deliveryStarted), draft while sending \(String(describing: whileSending)), after \(String(describing: chats.drafts[renamed.path]))")
        expect(AgentChatPanel.styled("[a](file:///Applications/Calculator.app) [b](https://example.com)").runs.compactMap(\.link).map(\.absoluteString) == ["https://example.com"],
               "an answer's link goes to the web, never to a file or another app")
    }

    /// A document that saves its text, for the save before a message.
    final class SavingDocument: NSDocument {
        var text = ""
        override func data(ofType typeName: String) throws -> Data { Data(text.utf8) }
        override func read(from data: Data, ofType typeName: String) throws { text = String(decoding: data, as: UTF8.self) }
    }
}
#endif
