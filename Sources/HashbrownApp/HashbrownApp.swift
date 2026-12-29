import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct HashbrownApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    /// Whether this launch brought settings over from the identifier Hashbrown had before 1.0.
    static var carriedOver = false

    init() {
        // Before anything reads a setting.
        Self.carriedOver = AppIdentity.carryOverSettings()
        // Hashbrown starts on its start page (StartWindow), not on an Open panel.
        // A setting, not a document controller of our own: SwiftUI makes its own at launch and crashes if one exists.
        UserDefaults.standard.register(defaults: ["NSShowAppCentricOpenPanelInsteadOfUntitledFile": false])
    }

    var body: some Scene {
        DocumentGroup(newDocument: HashbrownDocument()) { config in
            DocumentView(document: config.$document, fileURL: config.fileURL)
        }
        .defaultSize(width: 820, height: 980)
        .commands {
            SidebarToggle()
            HashbrownCommands()
        }
        Settings {
            SettingsView()
        }
    }
}

// scripts/check.sh builds the app with its own entry point, to run the page's edit path.
#if !APP_CHECKS
@main extension HashbrownApp {}
#endif

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillTerminate(_ notification: Notification) {
        PageMemory.finishWrites()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppState.shared.watchMacLook()
            FromAgents.shared.startedFor = []
        }
        // Tabs unless the Mac's own setting says otherwise, set before any window opens: set once launching had
        // finished, the files opened with the app were windows and later ones tabs.
        NSWindow.allowsAutomaticWindowTabbing = true
        UserDefaults.standard.register(defaults: ["AppleWindowTabbingMode": "always"])
        // hashbrown://activate?key=… links, from a purchase receipt, and hashbrown://open?path=…&heading=…,
        // for scripts and coding agents. Documents arrive by another event.
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(openLink(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        // Set here, before launching finishes, they take the place of AppKit's own (see openApplication).
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(openApplication(_:reply:)),
                                                     forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEOpenApplication))
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(reopenApplication(_:reply:)),
                                                     forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEReopenApplication))
        _ = NSDocument.startSavesInDefaultFolder
        _ = NSDocument.recordsAgentSaves
    }

    @objc private func openLink(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let text = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let link = URLComponents(string: text), link.scheme?.lowercased() == "hashbrown" else { return }
        func value(_ name: String) -> String? { link.queryItems?.first { $0.name == name }?.value }
        if let open = OpenLink.parse(text) {
            // Opens a file, at a heading or a line if one is named. A file that's already open comes forward.
            let url = URL(fileURLWithPath: open.path).standardizedFileURL
            // `hashbrown open` names who ran it: the file goes to the From agents window.
            if let sender = OpenLink.sender(text) {
                let anchor: Anchor? = open.line.map(Anchor.line) ?? open.heading.map(Anchor.heading)
                MainActor.assumeIsolated {
                    FromAgents.shared.arrived(url, from: sender, pane: OpenLink.pane(of: text), anchor: anchor)
                    StartWindow.close()
                }
                return
            }
            MainActor.assumeIsolated {
                if let line = open.line { Anchors.pending[url] = .line(line) } else if let heading = open.heading { Anchors.pending[url] = .heading(heading) }
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                    if let error { NSApp.presentError(error) }
                    NotificationCenter.default.post(name: Anchors.arrived, object: nil)
                }
            }
            return
        }
        guard link.host?.lowercased() == "activate" else { return }
        let key = value("key") ?? ""
        MainActor.assumeIsolated {
            let alert = NSAlert()
            if let problem = AppState.shared.activate(key) {
                alert.messageText = "That key didn’t work"
                alert.informativeText = problem
            } else {
                alert.messageText = "The spot is hidden"
                alert.informativeText = "Thank you for supporting Hashbrown. The Supported by spot is off this Mac’s toolbar for good."
            }
            alert.runModal()
        }
    }

    /// Whatever is opened with Hashbrown (Finder's Open With, `open -a`, the Dock icon). A folder opens in a new window's
    /// sidebar, as File › Open Workspace does: as a document it did nothing. Files go to the documents, as before.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { Self.open(urls) }
    }

    /// Opens with Hashbrown, and drops on the start page.
    @MainActor
    static func open(_ urls: [URL]) {
        let (folders, files) = route(urls)
        if !folders.isEmpty {
            var workspace = Workspace()
            workspace.add(folders)
            SidebarOpen.openWorkspace(workspace)
            StartWindow.close()
        }
        for url in files {
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                if let error { NSApp.presentError(error) }
            }
        }
    }

    /// Launched with nothing to open, or the Dock icon clicked: the start page where an empty Untitled page came
    /// before. The document app never asks `applicationShouldOpenUntitledFile` or `applicationShouldHandleReopen`
    /// (seen on macOS 26.5.1: launching opened two Untitled tabs), so the two events themselves are taken here.
    @objc private func openApplication(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        // A turn later: windows restored from the last session are open by then.
        DispatchQueue.main.async { MainActor.assumeIsolated { Self.showStart(atLaunch: true) } }
    }

    @objc private func reopenApplication(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        MainActor.assumeIsolated {
            NSApp.activate()
            // A minimized window comes back, as the Dock does by default; with none, the start page.
            if let window = NSApp.windows.first(where: { $0.isMiniaturized && $0.canBecomeMain }), !Self.anyWindowShowing {
                window.deminiaturize(nil)
            } else {
                Self.showStart()
            }
        }
    }

    @MainActor private static var anyWindowShowing: Bool {
        NSApp.windows.contains { $0.isVisible && $0.canBecomeMain }
    }

    @MainActor private static func showStart(atLaunch: Bool = false) {
        if startPageWanted(documents: NSDocumentController.shared.documents.count, windowShowing: anyWindowShowing,
                           atLaunch: atLaunch, unreadAtLaunch: unreadAtLaunch) { StartWindow.show() }
    }

    /// Files from agents not read yet were opened at launch, in the From agents window, in the start page's place.
    @MainActor private static var unreadAtLaunch = false

    /// The start page is for when nothing else is open: no document, and no window of any kind on screen. At
    /// launch, files from agents not read yet take its place; the Dock's, later, with every window closed, still shows.
    static func startPageWanted(documents: Int, windowShowing: Bool, atLaunch: Bool = false, unreadAtLaunch: Bool = false) -> Bool {
        documents == 0 && !windowShowing && !(atLaunch && unreadAtLaunch)
    }

    /// The folders (not a package: a bundle that's one file to Finder) and the rest.
    static func route(_ urls: [URL]) -> (folders: [URL], files: [URL]) {
        let folders = urls.filter { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])).map { $0.isDirectory == true && $0.isPackage != true } ?? false
        }
        return (folders, urls.filter { !folders.contains($0) })
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Windows macOS restores are open by now; the From agents window is never one of them.
        MainActor.assumeIsolated { Self.unreadAtLaunch = FromAgents.shared.openUnread() > 0 }
        // Command can change while the pointer is still and another view has keyboard focus.
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            if let window = NSApp.keyWindow, let content = window.contentView {
                let point = window.mouseLocationOutsideOfEventStream
                var hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
                while let view = hit, !(view is HBTextView) { hit = view.superview }
                if let text = hit as? HBTextView {
                    text.updatePointer(at: text.convert(point, from: nil), command: event.modifierFlags.contains(.command))
                }
            }
            return event
        }
        Updates.start()
        Task {
            if HashbrownApp.carriedOver { await OldIdentity.handOn() }
            await QuickLookRepair.repairIfNeeded()
        }
        // The start page asks about .md files once Hashbrown has been opened before (StartPane.asksForMarkdown).
        UserDefaults.hashbrown.set(UserDefaults.hashbrown.integer(forKey: "HBLaunches") + 1, forKey: "HBLaunches")
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        for saved in AppState.shared.workspaces {
            let item = NSMenuItem(title: saved.name ?? "", action: #selector(openWorkspace(_:)), keyEquivalent: "")
            item.representedObject = saved.name
            item.target = self
            menu.addItem(item)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        // Without the files that have gone, as on the start page.
        for url in StartPane.recent(StartPane.recentFiles(), limit: 10) {
            let item = NSMenuItem(title: url.lastPathComponent, action: #selector(openRecent(_:)), keyEquivalent: "")
            item.representedObject = url
            item.target = self
            menu.addItem(item)
        }
        if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
        let clear = NSMenuItem(title: "Clear Recently Opened", action: #selector(clearRecent), keyEquivalent: "")
        clear.target = self
        menu.addItem(clear)
        return menu
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
    }

    @objc private func openWorkspace(_ sender: NSMenuItem) {
        let name = sender.representedObject as? String
        MainActor.assumeIsolated {
            guard let saved = AppState.shared.workspaces.first(where: { $0.name == name }) else { return }
            SidebarOpen.openWorkspace(saved)
        }
    }

    @objc private func clearRecent() {
        NSDocumentController.shared.clearRecentDocuments(nil)
    }
}

struct HashbrownCommands: Commands {
    @FocusedObject private var page: PageController?
    @FocusedBinding(\.workspace) private var workspace
    @FocusedValue(\.searchSidebar) private var searchSidebar
    @FocusedValue(\.aboutSpot) private var aboutSpot
    @FocusedValue(\.saveWorkspace) private var saveWorkspace
    @ObservedObject private var app = AppState.shared
    @ObservedObject private var closedTabs = ClosedTabs.shared
    @ObservedObject private var agents = FromAgents.shared

    @MainActor static func canReopenClosedTab(_ closed: ClosedTabs? = nil) -> Bool { (closed ?? .shared).canReopen }

    private var editing: Binding<Bool> {
        Binding(get: { page?.editing ?? false }, set: { page?.setEditing($0) })
    }

    static func spellingMenu(for page: PageController?) -> SpellingMenu {
        SpellingMenu(page: page, canSpellCheck: page?.canSpellCheck == true)
    }

    var body: some Commands {
        // The bundle has no help book, so the system's own item said help wasn't available (B8.6).
        CommandGroup(replacing: .help) {
            Button("Hashbrown Help") { openHelp() }
                .keyboardShortcut("?", modifiers: .command)
        }
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { Updates.check() }
            Divider()
            Button("Welcome to Hashbrown") { openWelcome() }
            Button("What’s New") { showChangelog() }
            Button("Send Feedback…") { sendFeedback() }
            Button("Acknowledgements") { openAcknowledgements() }
            // The sheet the spot's own button opens. With no window to put it in, the same words in an alert.
            if AppState.supporterReady {
                Button("About the Supporter’s Spot…") { if let aboutSpot { aboutSpot() } else { showSupport() } }
            }
        }
        CommandGroup(after: .windowArrangement) {
            Button("Previous Tab") { NSApp.keyWindow?.selectPreviousTab(nil) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(page == nil)
            Button("Next Tab") { NSApp.keyWindow?.selectNextTab(nil) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(page == nil)
            Menu("Jump to Tab") {
                ForEach(1...9, id: \.self) { number in
                    Button("Tab \(number)") {
                        guard let group = NSApp.keyWindow?.tabGroup, group.windows.count >= number else { return }
                        group.selectedWindow = group.windows[number - 1]
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(number)")), modifiers: .command)
                }
            }
            .disabled(page == nil)
            Divider()
            // The list of files from agents, never out of reach: with every file read, the newest one opens it.
            Button("From Agents") { agents.showWindow() }
                .disabled(!agents.hasFiles)
        }
        CommandGroup(after: .newItem) {
            Button("New Tab") { newTab() }
                .keyboardShortcut("t")
            Button("Reopen Closed Tab") { closedTabs.reopen() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(!Self.canReopenClosedTab(closedTabs))
            // Asks for a name, then the folders, saves it and opens a window of its own.
            Button("New Workspace…") {
                if let made = Workspace.createInteractive() {
                    SidebarOpen.openWorkspace(made)
                    StartWindow.close()
                }
            }
            Button("Add Folder to Sidebar…") {
                let urls = Workspace.chooseFolders()
                workspace?.add(urls)
            }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(workspace == nil)
            if page?.folderReview != nil {
                Button("End Folder Review") { page?.folderReview = nil }
            } else {
                Button("Review This Folder") {
                    if let folder = page?.fileURL?.deletingLastPathComponent() {
                        page?.folderReview = FolderReview(folder, hidden: workspace?.hidden ?? [])
                    }
                }
                .disabled(page?.fileURL == nil)
            }
            // Pins the open file to this window's sidebar (also how a file outside its folders gets pinned).
            Button((page?.fileURL).map { workspace?.isPinned($0) == true } == true ? "Unpin This File" : "Pin This File") {
                if let file = page?.fileURL { workspace?.togglePin(file) }
            }
                .disabled(page?.fileURL == nil || workspace == nil)
            // This window's workspace only, and saved with it: off unless it's turned on.
            Toggle("Include JSON Files", isOn: Binding(get: { workspace?.includeJSON ?? false }, set: { workspace?.includeJSON = $0 }))
                .disabled(workspace?.folders.isEmpty != false)
            Toggle("Include HTML Files", isOn: Binding(get: { workspace?.includeHTML ?? false }, set: { workspace?.includeHTML = $0 }))
                .disabled(workspace?.folders.isEmpty != false)
            // What Hide Folder (a folder's own menu in the sidebar) has hidden in this window's workspace.
            HiddenFoldersMenu(hidden: workspace?.hiddenByName ?? []) { workspace?.hidden.subtract($0) }
            Menu("Open Workspace") {
                ForEach(app.workspaces, id: \.name) { saved in
                    Button(saved.name ?? "") { SidebarOpen.openWorkspace(saved) }
                }
                Divider()
                Menu("Delete Workspace") {
                    ForEach(app.workspaces, id: \.name) { saved in
                        Button(saved.name ?? "") { deleteWorkspace(saved.name ?? "") }
                    }
                }
            }
            .disabled(app.workspaces.isEmpty)
            // The front window's sheet, for a window with folders.
            Button("Save Workspace…") { saveWorkspace?() }
                .disabled(saveWorkspace == nil)
        }
        CommandGroup(after: .pasteboard) {
            // For handing a passage to a coding agent: its Markdown, where it is, or the file.
            Button("Copy as Markdown") { if let page { page.copy(page.selectionMarkdown()) } }
                .disabled(page?.kind != .markdown)
            Button("Copy Location") { if let page { page.copy(page.selectionLocation()) } }
                .disabled(page?.kind != .markdown || page?.fileURL == nil)
            Button("Copy Path") { if let page { page.copy(page.fileURL?.path) } }
                .disabled(page?.fileURL == nil)
            Divider()
            Group {
                Button("Find…") { page?.showFindBar() }
                    .keyboardShortcut("f")
                Button("Find Next") { page?.nextHit(1) }
                    .keyboardShortcut("g")
                Button("Find Previous") { page?.nextHit(-1) }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
            }
            .disabled(page == nil)
            // The sidebar's one field, searching file names or inside the files.
            Button("Find in Sidebar") {
                UserDefaults.hashbrown.set(false, forKey: SidebarSearch.inFiles)
                searchSidebar?()
            }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(searchSidebar == nil)
            Button("Search in Files") {
                UserDefaults.hashbrown.set(true, forKey: SidebarSearch.inFiles)
                searchSidebar?()
            }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(searchSidebar == nil)
            Button("Next Change") { page?.jumpToChange(1) }
                .keyboardShortcut("]", modifiers: [.control, .command])
                .disabled((page?.changeCount ?? 0) == 0)
            Button("Previous Change") { page?.jumpToChange(-1) }
                .keyboardShortcut("[", modifiers: [.control, .command])
                .disabled((page?.changeCount ?? 0) == 0)
            Divider()
            Button("Check Links…") { page?.checkLinks() }
                .keyboardShortcut("l", modifiers: [.command, .control])
                .disabled(page?.kind != .markdown)
            Button("Review Spelling…") { page?.toggleSpellingReview() }
                .disabled(page?.canReviewSpelling != true)
            Self.spellingMenu(for: page)
            Divider()
            // JSON's folds from the keyboard, for VoiceOver too: the gutter's triangles are for the pointer.
            Button("Fold") { page?.foldAtCaret(true) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option, .shift])
                .disabled(page?.jsonFolds.isEmpty != false)
            Button("Unfold") { page?.foldAtCaret(false) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option, .shift])
                .disabled(page?.jsonFolds.isEmpty != false)
            Button("Unfold All") { page?.unfoldAll() }
                .disabled(page?.foldedLines.isEmpty != false)
        }
        CommandGroup(before: .undoRedo) {
            Toggle("Edit Page", isOn: editing)
                .keyboardShortcut("e")
                .disabled(page?.canToggleEditing != true)
            Divider()
        }
        CommandMenu("Format") {
            Group {
                Button("Bold") { page?.toggleTrait(.boldFontMask) }
                    .keyboardShortcut("b")
                Button("Italic") { page?.toggleTrait(.italicFontMask) }
                    .keyboardShortcut("i")
                Button("Strikethrough") { page?.toggleStrike() }
                    .keyboardShortcut("x", modifiers: [.command, .shift])
                Button("Code") { page?.toggleCode() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                Button("Link…") { page?.makeLink() }
                    .keyboardShortcut("k")
                Divider()
                Button("Paragraph") { page?.setHeading(0) }
                    .keyboardShortcut("0", modifiers: [.command, .option])
                ForEach(1...4, id: \.self) { level in
                    Button("Heading \(level)") { page?.setHeading(level) }
                        .keyboardShortcut(KeyEquivalent(Character("\(level)")), modifiers: [.command, .option])
                }
                Divider()
                Button("Bulleted List") { page?.setStyle(.bullets) }
                    .keyboardShortcut("8", modifiers: [.command, .shift])
                Button("Numbered List") { page?.setStyle(.numbers) }
                    .keyboardShortcut("7", modifiers: [.command, .shift])
                Button("Task List") { page?.setStyle(.tasks) }
                    .keyboardShortcut("9", modifiers: [.command, .shift])
                Button("Quote") { page?.setStyle(.quote) }
                    .keyboardShortcut("'", modifiers: [.command, .shift])
                Button("Code Block") { page?.setStyle(.code) }
                    .keyboardShortcut("c", modifiers: [.command, .option])
                Divider()
                Button("Toggle Task") { page?.toggleTaskAtCaret() }
                    .keyboardShortcut(.return, modifiers: [.command, .option])
                // One command under two names: it opens the source of whichever is at the caret.
                Button("Edit Diagram") { page?.editSourceAtCaret() }
                Button("Edit HTML") { page?.editSourceAtCaret() }
                Divider()
                Button("Clear Formatting") { page?.clearFormatting() }
                    .keyboardShortcut("\\", modifiers: [.command, .shift])
            }
            .disabled(page?.editing != true || page?.kind != .markdown)
            Divider()
            Button("Comment…") { page?.openCommentComposer() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(page?.canComment != true)
        }
        CommandMenu("Insert") {
            InsertMenu(page: page)
                .disabled(page?.editing != true || page?.kind != .markdown)
        }
        CommandGroup(after: .sidebar) {
            Button("Command Palette…") { page?.palette = .commands }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(page == nil)
            // The palette's headings, straight away.
            Button("Go to Heading…") { page?.palette = .headings }
                .keyboardShortcut("o", modifiers: [.control, .command])
                .disabled(page?.kind != .markdown || page?.headings.isEmpty != false)
            Button("Show Backlinks") { page?.palette = .backlinks }
                .disabled(page?.kind != .markdown || page?.fileURL == nil)
            // ⌘R, as in iA Writer's side-by-side preview. ⌘\ is 1Password's default Autofill key and never arrives.
            Button("Markdown Beside the Page") { page?.toggleSource() }
                .keyboardShortcut("r")
                .disabled(page?.kind != .markdown)
            Button(page?.localReview == nil ? "Version History" : "Local History") { page?.toggleHistory() }
                .disabled(page?.canCompare != true)
            Button("Compare with Selected Version") { page?.toggleDiff() }
                .keyboardShortcut("d", modifiers: [.command, .control])
                .disabled(page?.canCompare != true)
            if Rex.path != nil {
                Button("Chat with Agent") { page?.toggleChat() }
                    .disabled(page?.canChat != true)
            }
            if let page, page.localReview != nil {
                Button("Mark Changes as Reviewed") { page.markReviewed() }
                    .disabled(!page.canMarkReviewed)
            }
            Toggle("Mark Changes in the Margin", isOn: Binding(get: { page?.showChanges ?? true }, set: { _ in page?.toggleChanges() }))
                .disabled(page == nil)
            Divider()
            Button("Document Statistics") { page?.toggleStats() }
                .keyboardShortcut("i", modifiers: [.command, .option])
                .disabled(page == nil)
            Toggle("Show Word Count", isOn: $app.showWordCount)
                .disabled(page == nil)
            Divider()
            Menu("Theme") { ThemeMenu() }
            Divider()
            Group {
                Button("Zoom In") { page?.zoom(by: 1.1, anchor: nil) }
                    .keyboardShortcut("=")
                Button("Zoom Out") { page?.zoom(by: 1 / 1.1, anchor: nil) }
                    .keyboardShortcut("-")
                Button("Actual Size") { page?.zoomReset() }
                    .keyboardShortcut("0")
            }
            .disabled(page == nil)
        }
        // Each command goes to the front window's page only.
        CommandGroup(replacing: .printItem) {
            Button("Print…") { page?.printDocument() }
                .keyboardShortcut("p")
                .disabled(page == nil)
        }
        CommandGroup(after: .importExport) {
            Button("Export as PDF…") { page?.exportPDF() }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(page == nil)
            Button("Export as HTML…") { page?.exportHTML() }
                .disabled(page?.kind != .markdown)
            Button("Export as Markdown Without Comments…") { page?.exportMarkdownWithoutComments() }
                .disabled(page?.kind != .markdown)
            // Reveal in Finder is in here too. It was only in the toolbar, which has it no longer.
            Menu("Open With") { OpenWithItems(url: page?.fileURL) }
                .disabled(page == nil)
        }
    }

    private func deleteWorkspace(_ name: String) {
        guard Workspace.confirm("Delete the workspace “\(name)”?", "Any window showing it closes. Its folders and files stay where they are.", button: "Delete") else { return }
        app.deleteWorkspace(named: name)
    }

    private func openWelcome() {
        PendingDocument.prepare(WelcomeDocument.text)
        NSDocumentController.shared.newDocument(nil)
    }

    private func openHelp() {
        PendingDocument.prepare(HelpDocument.text())
        NSDocumentController.shared.newDocument(nil)
    }

    /// The notices of what Hashbrown is built with, as a page to read.
    private func openAcknowledgements() {
        guard let text = bundled("ACKNOWLEDGEMENTS") else { return NSSound.beep() }
        PendingDocument.prepare(text)
        NSDocumentController.shared.newDocument(nil)
    }

    private func bundled(_ page: String) -> String? {
        Bundle.main.url(forResource: page, withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    private func newTab() {
        // With the app behind another (the menu pressed by an accessibility tool), no window is key: the front page then.
        let front = NSApp.keyWindow ?? NSApp.orderedWindows.first { $0.isVisible && NSDocumentController.shared.document(for: $0) != nil }
        if let window = front, NSDocumentController.shared.document(for: window) != nil {
            WindowTabs.newTab(after: window)
        } else {
            NSDocumentController.shared.newDocument(nil)
        }
    }

    private func sendFeedback() {
        let alert = NSAlert()
        alert.messageText = "Send feedback"
        alert.informativeText = "Write a note. Hashbrown copies it so you can paste it wherever you like. Nothing is sent on its own."
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 380, height: 120))
        view.font = NSFont.systemFont(ofSize: 13)
        view.string = ""
        alert.accessoryView = view
        alert.addButton(withTitle: "Copy Note")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(view.string, forType: .string)
    }

    private func showSupport() {
        let alert = NSAlert()
        alert.messageText = "The supporter’s spot"
        alert.informativeText = "Hashbrown is free, and the Supported by spot in the toolbar is what pays for it. One company takes it for a set time and everyone sees the same one: nothing is chosen for you, and nothing tracks you. A one-time purchase hides it for good on up to three Macs. No subscription. Enter your key in Settings → Supporter."
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "Later")
        if alert.runModal() == .alertFirstButtonReturn {
            SettingsView.open()
        }
    }

    /// Every version's release notes, the newest first (scripts/build.sh joins docs/releases into the page).
    private func showChangelog() {
        guard let text = bundled("WhatsNew") else { return NSSound.beep() }
        PendingDocument.prepare(text)
        newTab()
    }
}

extension NSDocument {
    /// A page never saved is saved first in the default folder: its Save panel starts there, not in the panel's
    /// last folder. Done in `prepareSavePanel(_:)`, which AppKit asks before it shows the panel and which SwiftUI's
    /// documents (`SwiftUI.PlatformDocument`) leave as NSDocument has it: setting the folder once the panel was a
    /// sheet came too late (the owner's preview, 2026-12-17). Export panels are none of the document's.
    static let startSavesInDefaultFolder: Void = {
        guard let own = class_getInstanceMethod(NSDocument.self, #selector(NSDocument.prepareSavePanel(_:))),
              let ours = class_getInstanceMethod(NSDocument.self, #selector(NSDocument.hashbrownPrepareSavePanel(_:))) else { return }
        method_exchangeImplementations(own, ours)
    }()

    /// In place of `prepareSavePanel(_:)` once swapped: this calls AppKit's own.
    @objc private func hashbrownPrepareSavePanel(_ panel: NSSavePanel) -> Bool {
        let proceed = hashbrownPrepareSavePanel(panel)
        if fileURL == nil {
            let folder = MainActor.assumeIsolated { AppState.shared.defaultFolder }
            // Made when first needed: the first write under ~/Documents asks for the Mac's permission.
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            panel.directoryURL = folder
        }
        return proceed
    }
}
