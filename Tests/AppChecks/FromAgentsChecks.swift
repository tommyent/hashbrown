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

        // The copies: the temporary files only, in the default folder, under the sender's name.
        let firstCopy = AgentFiles.copyURL(for: first.path, sender: lead, in: defaults)
        let secondCopy = AgentFiles.copyURL(for: second.path, sender: lead, in: defaults)
        // (The checks' home is in the system's temporary folder, so their "project" is temporary too: the rule
        // that a project's file gets no copy is AgentFilesTests'.)
        let projectCopied = agents.records.first { $0.path == third.path }?.copy != nil
        expect(fm.fileExists(atPath: firstCopy.path) && fm.fileExists(atPath: secondCopy.path)
               && projectCopied == AgentFiles.isTemporary(third.path)
               && firstCopy.path.hasPrefix(defaults.appendingPathComponent("From agents/hashbrown-lead").path),
               "a temporary file is copied into From agents/<sender>/, a file elsewhere isn't",
               "copies \(fm.fileExists(atPath: firstCopy.path)) \(fm.fileExists(atPath: secondCopy.path)), project copied \(projectCopied), at \(firstCopy.path)")
        func wait(_ done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        // Read again from disk after the agent rewrote it: the copy follows.
        try? Data("# plan.md\n\nRewritten.\n".utf8).write(to: first)
        NotificationCenter.default.post(name: ReadRecord.changed, object: nil)
        wait { (try? String(contentsOf: firstCopy, encoding: .utf8))?.contains("Rewritten") == true }
        expect((try? String(contentsOf: firstCopy, encoding: .utf8))?.contains("Rewritten") == true,
               "the copy follows the file when it's read again")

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

        // Launch: the windows close at quit; the unread ones come back as one window's tabs, the read one doesn't.
        for tab in group(of: second) { tab.performClose(nil) }
        for document in documents where document.fileURL != plain { NSDocumentController.shared.removeDocument(document) }
        let opened = agents.openUnread()
        let back = group(of: second)
        expect(opened == 2 && back.count == 2 && Set(back) == Set(group(of: third))
               && NSDocumentController.shared.document(for: first) == nil && NSDocumentController.shared.document(for: firstCopy) == nil,
               "at launch the two unread files are the two tabs of one window; the read one stays in the list",
               "opened \(opened), tabs \(back.count)")
        _ = models
    }
}
#endif
