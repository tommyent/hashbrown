import AppKit
import CryptoKit
import SwiftUI

/// What a window does with its workspace: its folders, the ones it hides, and the panels that change them.
/// The workspace itself, what's saved of it, is in Core (Workspace.swift).
extension Workspace {
    /// Takes a folder out of the sidebar, and with it the folders hidden inside it: added again, it's whole.
    mutating func remove(_ folder: URL) {
        folders.removeAll { $0 == folder }
        hidden = hidden.filter { !$0.isInside(folder) }
    }

    private static func pinKey(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    func isPinned(_ url: URL) -> Bool {
        let key = Self.pinKey(url)
        return pinned.contains { Self.pinKey($0) == key }
    }

    /// Pins `url` at the end of the pinned list in order, without duplicates.
    mutating func pin(_ url: URL) {
        guard !isPinned(url) else { return }
        pinned.append(url.standardizedFileURL)
    }

    mutating func unpin(_ url: URL) {
        let key = Self.pinKey(url)
        pinned.removeAll { Self.pinKey($0) == key }
    }

    mutating func togglePin(_ url: URL) {
        if isPinned(url) { unpin(url) } else { pin(url) }
    }

    /// Unfolds `folder` and the folders from it down to `last`: where New File… or New Folder… made something.
    mutating func unfold(from folder: URL, to last: URL) {
        var way = folder
        expanded.insert(way)
        for part in last.pathComponents.dropFirst(folder.pathComponents.count) {
            way.appendPathComponent(part, isDirectory: true)
            expanded.insert(way)
        }
    }

    /// Pinned files that exist on disk right now, in the order they were pinned, narrowed by sidebar name search.
    func visiblePinned(matching query: String = "") -> [URL] {
        let present = pinned.filter { FileManager.default.fileExists(atPath: $0.path) }
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return present }
        return present.filter { FolderScan.filter(FolderNode(url: $0, children: nil), query: trimmed) != nil }
    }

    /// The quieter folder shown after a pinned file's name: relative inside an added workspace folder (that
    /// folder's name first), or its `~`-abbreviated folder when outside the workspace's folders.
    func pinnedFolder(of file: URL) -> String {
        let parent = file.deletingLastPathComponent()
        let realFile = file.realPath
        if let root = folders.first(where: { realFile.hasPrefix($0.realPath + "/") }) {
            let rest = parent.realPath.dropFirst(root.realPath.count)
            return root.lastPathComponent + rest
        }
        return (parent.path as NSString).abbreviatingWithTildeInPath
    }

    /// The hidden folders that are there, each with what to call it: its path from the added folder it's
    /// in, that one's name first ("dev/site/vendor"). In that order. One that isn't there now (renamed,
    /// moved, a build folder between builds) has nothing to show; it stays hidden for when it's back.
    var hiddenByName: [(url: URL, name: String)] {
        hidden.filter { FileManager.default.fileExists(atPath: $0.path) }.map { url in
            guard let root = folders.first(where: { url.isInside($0) }) else { return (url, url.path) }
            return (url, root.lastPathComponent + url.path.dropFirst(root.realPath.count))
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The folder offered to a window with no folders, by the file it shows: that file's own. None for a new page.
    static func folder(of file: URL?) -> URL? {
        file.flatMap { $0.isFileURL ? $0.deletingLastPathComponent() : nil }
    }

    /// Adds folders to the sidebar. One that's already inside a listed folder isn't listed a second time (it was,
    /// and search then found each of its files twice): the folders on the way to it are unfolded, it's kept
    /// listed if it's empty (`MadeFolders`), and it's returned, as the sidebar lists it, to be shown. A folder
    /// hidden there is added as before, on its own.
    @discardableResult
    mutating func add(_ urls: [URL]) -> URL? {
        RecentFolders.record(urls)
        var shown: URL?
        for url in urls where !folders.contains(url) {
            let real = url.realPath
            func under(_ folder: URL) -> Bool { real.hasPrefix(folder.realPath + "/") }
            /// Unfolds the folders from `root` down to the one at `path`, and gives that one as the sidebar lists it.
            func unfold(_ root: URL, to path: String) -> URL? {
                expanded.insert(root)
                let parts = path.dropFirst(root.realPath.count).split(separator: "/").map(String.init)
                var last: URL?
                // From the folder as it was added and as it really is: its rows are named by where they really are.
                for base in [root, URL(fileURLWithPath: root.realPath, isDirectory: true)] {
                    var way = base
                    for part in parts {
                        way.appendPathComponent(part, isDirectory: true)
                        expanded.insert(way)
                    }
                    last = way
                }
                return last
            }
            guard let root = folders.first(where: under), !hidden.contains(where: { real == $0.realPath || under($0) }) else {
                // The other way round: a folder that holds listed ones takes their place, each unfolded inside
                // it. Listed beside it, their files showed twice (the review, 2026-12-09). Only the ones its own
                // list goes down to: one under a folder the walk never enters (a dot folder, node_modules, a
                // hidden one), or under one hidden here itself, would be gone from the sidebar and from search
                // (the second review). An empty one is kept listed, as below.
                let held = hidden.contains { $0.realPath == real } ? []
                    : folders.filter { FolderScan.reaches($0.realPath, from: real, hidden: Set(hidden)) }
                if let first = held.first.flatMap(folders.firstIndex(of:)) {
                    folders.removeAll(where: held.contains)
                    folders.insert(url, at: first)
                    for folder in held { unfold(url, to: folder.realPath).map(MadeFolders.add) }
                } else {
                    folders.append(url)
                }
                expanded.insert(url)
                continue
            }
            shown = unfold(root, to: real)
            if let shown { MadeFolders.add(shown) }
        }
        // The sidebar brings its row into view, whichever command added it (`FolderList`).
        if let shown { NotificationCenter.default.post(name: Workspace.alreadyListed, object: shown) }
        return shown
    }

    /// A folder was added that a listed folder already holds: the notification's object is that folder.
    static let alreadyListed = Notification.Name("hbFolderAlreadyListed")

    /// Asks before touching a workspace, so one that changes while the panel is up isn't written back stale.
    @MainActor
    static func chooseFolders() -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose folders to list in the sidebar. Their Markdown files and subfolders appear there."
        return panel.runModal() == .OK ? panel.urls : []
    }

    /// What New File… says to a name whose file the page would only show.
    struct ReadOnlyKind: LocalizedError {
        var errorDescription: String? { "Hashbrown opens JSON and HTML files for reading only. Give the file another ending, such as .md." }
    }

    /// New File…'s file: `typed` in `folder`, with the folders its name goes through ("drafts/idea.md") made
    /// on the way and `.md` for a name with no ending. Never over a file that's there, never outside the folder,
    /// never a JSON or HTML file.
    static func create(_ typed: String, in folder: URL, contents: Data = Data()) throws -> URL {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = (name.isEmpty ? "Untitled" : name).split(separator: "/").map(String.init)
        guard let last = parts.last, !parts.contains(where: { $0 == ".." || $0 == "." }) else { throw CocoaError(.fileWriteInvalidFileName) }
        // An empty file of a kind the page only shows (`PageController.canToggleEditing`) could never be written in.
        let kind = FilePrep.detect(filename: last)
        guard kind != .json, kind != .html else { throw ReadOnlyKind() }
        let file = parts.dropLast().reduce(folder) { $0.appendingPathComponent($1, isDirectory: true) }
            .appendingPathComponent((last as NSString).pathExtension.isEmpty ? last + ".md" : last, isDirectory: false)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: file, options: .withoutOverwriting)
        return file
    }

    /// Creates a file in `folder` with the exact bytes of `template` (byte for byte).
    static func create(_ typed: String, in folder: URL, from template: URL) throws -> URL {
        let bytes = try Data(contentsOf: template)
        return try create(typed, in: folder, contents: bytes)
    }

    /// New Folder…'s folder: `typed` in `folder`, with the folders its name goes through made on the way.
    /// Never one that's there already, never outside the folder.
    static func createFolder(_ typed: String, in folder: URL) throws -> URL {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = (name.isEmpty ? "Untitled Folder" : name).split(separator: "/").map(String.init)
        guard !parts.isEmpty, !parts.contains(where: { $0 == ".." || $0 == "." }) else { throw CocoaError(.fileWriteInvalidFileName) }
        let made = parts.reduce(folder) { $0.appendingPathComponent($1, isDirectory: true) }
        try FileManager.default.createDirectory(at: made.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: made, withIntermediateDirectories: false)
        return made
    }

    /// Asks for a name until `make` takes it or the person cancels (nil). A name that can't be used is said in
    /// the dialog, with the name still there to change: an alert of its own closed the dialog, and the next try
    /// started from the menu again.
    @MainActor
    static func askName<T>(_ title: String, hint: String, placeholder: String, label: String,
                           initial: String = "", button: String = "Create",
                           make: (String) throws -> T) -> T? {
        var typed = initial, problem: String?
        while true {
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = problem ?? hint
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
            field.placeholderString = placeholder
            field.stringValue = typed
            field.setAccessibilityLabel(label)
            alert.accessoryView = field
            alert.addButton(withTitle: button)
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field
            guard alert.runModal() == .alertFirstButtonReturn else { return nil }
            typed = field.stringValue
            do { return try make(typed) } catch { problem = error.localizedDescription }
        }
    }

    /// New File… asks for the name. Nil when it's cancelled.
    @MainActor
    static func newFile(in folder: URL) -> URL? {
        askName("New file in “\(folder.lastPathComponent)”", hint: "A name like drafts/idea.md makes the folder too.",
                placeholder: "Untitled.md", label: "File name") { try create($0, in: folder) }
    }

    /// New from Template… asks for the name as New File… does and writes the template's exact bytes.
    @MainActor
    static func newFile(in folder: URL, from template: URL) -> URL? {
        let bytes: Data
        do {
            bytes = try Data(contentsOf: template)
        } catch {
            NSApp.presentError(error)
            return nil
        }
        let title = template.deletingPathExtension().lastPathComponent
        return askName("New “\(title)” in “\(folder.lastPathComponent)”",
                       hint: "A name like drafts/idea.md makes the folder too.",
                       placeholder: "Untitled.md", label: "File name") { try create($0, in: folder, contents: bytes) }
    }

    /// New Folder… asks for the name, and has the sidebar list the folder while it's empty (`MadeFolders`).
    @MainActor
    static func newFolder(in folder: URL) -> URL? {
        askName("New folder in “\(folder.lastPathComponent)”", hint: "A name like plans/spring makes both folders.",
                placeholder: "Untitled Folder", label: "Folder name") {
            let made = try createFolder($0, in: folder)
            MadeFolders.add(made)
            return made
        }
    }

    /// Save Workspace's name field, filled with the name it has or its first folder's. Named for VoiceOver,
    /// which read it as a bare text field (B8.1).
    @MainActor
    static func nameField(for workspace: Workspace) -> NSTextField {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = workspace.name ?? workspace.folders.first?.lastPathComponent ?? ""
        field.placeholderString = "Workspace name"
        field.setAccessibilityLabel("Workspace name")
        return field
    }

    @MainActor
    static func confirm(_ message: String, _ detail: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    enum NameError: LocalizedError, Equatable {
        case empty
        case taken(String)

        var errorDescription: String? {
            switch self {
            case .empty: "Type a name for the workspace."
            case .taken(let name): "A workspace named “\(name)” already exists. Choose another name."
            }
        }
    }

    /// Checks a workspace name for New Workspace… or Rename…. Never allows replacing another saved workspace.
    static func validateName(_ typed: String, existing: [Workspace], allowing current: String? = nil) -> Result<String, NameError> {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .failure(.empty) }
        if name != current, existing.contains(where: { $0.name == name }) {
            return .failure(.taken(name))
        }
        return .success(name)
    }

    @MainActor
    static func askNewName(existing: [Workspace]) -> String? {
        askName("New Workspace", hint: "Choose a name, then pick the folders for this workspace.",
                placeholder: "Workspace name", label: "Workspace name", button: "Choose Folders…") {
            try validateName($0, existing: existing).get()
        }
    }

    @MainActor
    static func askRename(from current: String, existing: [Workspace]) -> String? {
        askName("Rename Workspace", hint: "Rename “\(current)”.",
                placeholder: "Workspace name", label: "Workspace name", initial: current, button: "Rename") {
            try validateName($0, existing: existing, allowing: current).get()
        }
    }

    /// Asks for a unique workspace name and folders without saving yet (nil if cancelled).
    @MainActor
    static func promptNew() -> Workspace? {
        guard let name = askNewName(existing: AppState.shared.workspaces) else { return nil }
        let folders = chooseFolders()
        guard !folders.isEmpty else { return nil }
        var made = Workspace()
        made.name = name
        made.add(folders)
        return made
    }

    /// Asks for a name, then folders, saves the workspace under that name and returns it. Nil if cancelled.
    @MainActor
    static func createInteractive() -> Workspace? {
        guard let made = promptNew() else { return nil }
        AppState.shared.saveWorkspace(made)
        return made
    }
}

/// Markdown templates offered under New from Template… in the sidebar's + and folder menus.
enum Templates {
    struct Item: Identifiable, Equatable {
        let url: URL
        /// Shown in the menu: the filename without its Markdown extension.
        let name: String
        var id: URL { url }
    }

    /// Visible Markdown files directly inside `folder`, sorted in Finder order, by name without extension.
    /// Empty when no folder is set or the folder no longer exists.
    static func list(in folder: URL?) -> [Item] {
        guard let folder else { return [] }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue,
              let entries = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return []
        }
        return entries.compactMap { url in
            let resolved = url.resolvingSymlinksInPath()
            var entryIsDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &entryIsDir), !entryIsDir.boolValue else { return nil }
            guard FilePrep.detect(filename: url.lastPathComponent).isMarkdown else { return nil }
            return Item(url: url.standardizedFileURL, name: url.deletingPathExtension().lastPathComponent)
        }
        .sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame
                ? $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
                : order == .orderedAscending
        }
    }

    @MainActor
    static func chooseFolder(startingAt current: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = current
        panel.prompt = "Choose"
        panel.message = "Choose a folder of Markdown files to offer under New from Template."
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// The sidebar's workspace menu (above the search field): title, rows, and unsaved-folder prompt.
enum WorkspaceMenu {
    enum Row: Equatable {
        case saved(name: String, ticked: Bool)
        case divider
        case newWorkspace
        case saveWorkspace(enabled: Bool)
        case rename(String)
        case delete(String)
    }

    /// The workspace's name, "Folders" for unsaved folders, or nil when the window has no folders.
    static func title(for workspace: Workspace) -> String? {
        if let name = workspace.name { return name }
        return workspace.folders.isEmpty ? nil : "Folders"
    }

    /// Every row of the sidebar workspace menu, in order.
    static func rows(for workspace: Workspace, saved: [Workspace]) -> [Row] {
        var items: [Row] = []
        for entry in saved {
            guard let name = entry.name else { continue }
            items.append(.saved(name: name, ticked: workspace.name == name))
        }
        if !items.isEmpty { items.append(.divider) }
        items.append(.newWorkspace)
        items.append(.saveWorkspace(enabled: !workspace.folders.isEmpty))
        if let name = workspace.name, saved.contains(where: { $0.name == name }) {
            items.append(.divider)
            items.append(.rename(name))
            items.append(.delete(name))
        }
        return items
    }
}

enum WorkspaceSwitch {
    enum Choice { case save, dontSave, cancel }
    static let buttonTitles = ["Save…", "Don’t Save", "Cancel"]

    /// Whether switching away from `current` in place needs to ask about unsaved folders first.
    static func needsPrompt(from current: Workspace, to target: Workspace) -> Bool {
        current.name == nil && !current.folders.isEmpty && current != target
    }

    /// Asks whether to save this window's unsaved folders before replacing them in the sidebar.
    @MainActor
    static func askUnsaved(switchingTo targetName: String) -> Choice {
        let alert = NSAlert()
        alert.messageText = "Save this window’s folders before switching?"
        alert.informativeText = "These folders aren’t saved as a workspace yet. Switching to “\(targetName)” replaces what the sidebar lists; your open tabs stay."
        for title in buttonTitles { alert.addButton(withTitle: title) }
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .dontSave
        default: return .cancel
        }
    }
}

extension URL {
    /// Where the folder really is, with no link left in its path; its own path if it can't be found.
    var realPath: String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }

    /// Whether this, a folder or file as the sidebar lists it, is somewhere under an added folder. What's
    /// listed is named by where it really is; an added folder may have been reached through a link. This
    /// one needn't be there any more: a hidden build folder comes and goes.
    func isInside(_ folder: URL) -> Bool {
        path.hasPrefix(folder.realPath + "/")
    }
}

struct WorkspaceKey: FocusedValueKey { typealias Value = Binding<Workspace> }

struct SidebarSearchKey: FocusedValueKey { typealias Value = () -> Void }

struct SidebarShownKey: FocusedValueKey { typealias Value = Binding<Bool> }

/// View → Show Sidebar (⌃⌘S), in the system command's place: the sidebar is the app's own column, which the
/// system's command doesn't know.
struct SidebarToggle: Commands {
    @FocusedBinding(\.sidebarShown) private var shown
    @AppStorage(WindowTabs.inSidebar, store: .hashbrown) private var tabsInSidebar = false

    var body: some Commands {
        CommandGroup(replacing: .sidebar) {
            Button(shown == true ? "Hide Sidebar" : "Show Sidebar") { shown?.toggle() }
                .keyboardShortcut("s", modifiers: [.control, .command])
                .disabled(shown == nil)
            // Turned on, it shows the sidebar too: the tabs are listed only while it's open.
            Toggle("Tabs in Sidebar", isOn: Binding(get: { tabsInSidebar }, set: { on in
                tabsInSidebar = on
                if on { shown = true }
            }))
        }
    }
}

struct SaveWorkspaceKey: FocusedValueKey { typealias Value = () -> Void }

enum SidebarSearch {
    /// The settings key for whether the sidebar's field searches inside the files.
    static let inFiles = "sidebarSearchesInsideFiles"
}

extension FocusedValues {
    var workspace: Binding<Workspace>? {
        get { self[WorkspaceKey.self] }
        set { self[WorkspaceKey.self] = newValue }
    }

    /// Whether the front window's sidebar is showing.
    var sidebarShown: Binding<Bool>? {
        get { self[SidebarShownKey.self] }
        set { self[SidebarShownKey.self] = newValue }
    }

    /// Shows the window's sidebar and puts the caret in its search field.
    var searchSidebar: (() -> Void)? {
        get { self[SidebarSearchKey.self] }
        set { self[SidebarSearchKey.self] = newValue }
    }

    /// Opens Save Workspace's sheet in the front window, which has folders.
    var saveWorkspace: (() -> Void)? {
        get { self[SaveWorkspaceKey.self] }
        set { self[SaveWorkspaceKey.self] = newValue }
    }
}

/// When each file was last shown in a window, so the sidebar can mark the ones another app has changed since:
/// the start of a review queue for agents' reports (B7.6). Only files read here are on record, the newest 2,000.
enum ReadRecord {
    static let key = "readDates"
    static let changed = Notification.Name("hbReadRecordChanged")

    static func dates() -> [String: Double] {
        UserDefaults.hashbrown.dictionary(forKey: key) as? [String: Double] ?? [:]
    }

    /// The file is on screen as it is now.
    static func mark(_ url: URL) {
        var dates = dates()
        dates[url.resolvingSymlinksInPath().path] = Date().timeIntervalSince1970
        if dates.count > 2000 { dates = Dictionary(uniqueKeysWithValues: dates.sorted { $0.value > $1.value }.prefix(2000).map { ($0.key, $0.value) }) }
        UserDefaults.hashbrown.set(dates, forKey: key)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    /// The files in these folders read here before and changed after, by their real paths. Only those on record
    /// are asked their dates, a second's leeway each.
    static func changedSinceRead(in folders: [URL]) -> Set<String> {
        let roots = folders.map { $0.resolvingSymlinksInPath().path + "/" }
        return Set(dates().filter { path, read in
            guard roots.contains(where: { path.hasPrefix($0) }),
                  let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { return false }
            return modified.timeIntervalSince1970 > read + 1
        }.keys)
    }
}

/// Scanned folders, shared by every window, so a folder that's in several is scanned once.
///
/// A folder is scanned when it's first shown and again when something in it changes, which is how files
/// added by other apps appear, and how the marks follow a commit. It used to be scanned every time Hashbrown
/// came to the front, changed or not.
@MainActor
final class FolderTrees: ObservableObject {
    /// The folders as most sidebars list them: their Markdown files.
    static let shared = FolderTrees(json: false)
    /// The same folders for a workspace that includes JSON files: listed, watched and kept on record apart,
    /// so a sidebar without them never carries or redraws for them.
    static let withJSON = FolderTrees(json: true)
    static let withHTML = FolderTrees(json: false, html: true)
    static let withJSONAndHTML = FolderTrees(json: true, html: true)
    /// The listings for workspaces that hide folders, one for each set of hidden folders in use, and only
    /// while a sidebar holds it: let go, it stops watching.
    private static var hiding: [Listing: () -> FolderTrees?] = [:]
    private struct Listing: Hashable {
        var json: Bool
        var html: Bool
        var hidden: Set<URL>
    }

    /// The listing a workspace's sidebar shows: the folders with or without their JSON files, and without
    /// the folders it hides.
    static func listing(json: Bool, html: Bool = false, hidden: Set<URL> = []) -> FolderTrees {
        if hidden.isEmpty { return html ? (json ? withJSONAndHTML : withHTML) : (json ? withJSON : shared) }
        let key = Listing(json: json, html: html, hidden: hidden)
        if let trees = hiding[key]?() { return trees }
        hiding = hiding.filter { $0.value() != nil }
        let trees = FolderTrees(json: json, html: html, hidden: hidden)
        hiding[key] = { [weak trees] in trees }
        return trees
    }

    private static var all: [FolderTrees] { [shared, withJSON, withHTML, withJSONAndHTML] + hiding.values.compactMap { $0() } }

    /// The Markdown files of a folder some sidebar lists, whichever way it's listed.
    static func markdown(in folder: URL) -> [URL] {
        all.lazy.compactMap { $0.trees[folder] }.first?.files.filter { FilePrep.detect(filename: $0.lastPathComponent).isMarkdown } ?? []
    }

    /// Scans every active listing that includes a folder containing `file`, so a file made outside the sidebar
    /// (such as `@` Create and link) appears right away without waiting for the watch throttle.
    static func scanAll(containing file: URL) {
        let real = file.realPath
        for trees in all {
            for root in trees.shown where real.hasPrefix(root.realPath + "/") { trees.scan(root) }
        }
    }

    let json: Bool
    let html: Bool
    /// The folders this listing leaves out: never read, and changes in them aren't a reason to scan.
    let hidden: Set<URL>
    @Published private(set) var trees: [URL: FolderNode] = [:]
    /// Markdown files that differ from their repository's last commit, by path: "M" changed, "A" added,
    /// "U" not tracked yet. Read again with each scan.
    @Published private(set) var status: [String: Character] = [:]
    /// Files read here that another app has changed since, by real path (`ReadRecord`). Read again with each scan
    /// and whenever a file is read.
    @Published private(set) var unread: Set<String> = []
    private var statusByFolder: [URL: [String: Character]] = [:]

    func refreshUnread() {
        let now = ReadRecord.changedSinceRead(in: Array(shown))
        if now != unread { unread = now }
    }
    private var scanning: Set<URL> = []
    private var watchers: [URL: FolderWatcher] = [:]
    /// Folders that changed while they were being scanned: scanned once more when that scan is done.
    private var changedMeanwhile: Set<URL> = []
    /// Folders with a scan put off until `notBefore`, so a build writing files all the while doesn't have the
    /// folder scanned back to back.
    private var putOff: Set<URL> = []
    private var notBefore: [URL: Date] = [:]
    /// How many times each folder has been scanned (the checks count them).
    private(set) var scans: [URL: Int] = [:]
    /// What this listing last read from each folder's record or wrote to it.
    private var recorded: [URL: FolderNode] = [:]

    private init(json: Bool, html: Bool = false, hidden: Set<URL> = []) {
        self.json = json
        self.html = html
        self.hidden = hidden
        // Only a folder that can't be watched (the watch didn't start: some network volumes) is scanned when
        // Hashbrown comes to the front. A watched one needs no such scan: the watch itself says when changes
        // were dropped or the folder was moved, and that counts as a change like any other.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                for url in self.shown where self.watchers[url] == nil { self.scan(url) }
            }
        }
        NotificationCenter.default.addObserver(forName: ReadRecord.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshUnread() }
        }
    }

    /// The folders this listing has now: listed, watched, and scanned when they change.
    private(set) var shown: Set<URL> = []
    /// How many sidebars list each folder through this listing. The last to let go has it forgotten, so a
    /// folder nobody lists this way any more isn't watched or scanned: the listing a sidebar had before it
    /// hid a folder would otherwise go on scanning that folder, hidden one and all, until the app quit.
    private var holds: [URL: Int] = [:]

    /// A sidebar starts listing a folder through this listing.
    func hold(_ url: URL) {
        holds[url, default: 0] += 1
        show(url)
    }

    /// A sidebar stops: it lists the folder another way now, or not at all, or it has gone.
    func release(_ url: URL) {
        guard let count = holds[url] else { return }
        holds[url] = count > 1 ? count - 1 : nil
        if count == 1 { forget(url) }
    }

    /// Lists a folder: at once with what it held when it was last scanned, if that's on record, then by
    /// scanning it, and from then on again whenever something in it changes.
    func show(_ url: URL) {
        guard shown.insert(url).inserted else { return }
        if let last = SidebarRecord.read(url, json: json, html: html, hidden: hidden(in: url)) {
            trees[url] = last
            recorded[url] = last
        } else if !hidden.isEmpty, let other = FolderTrees.all.lazy.filter({ $0.json == self.json && $0.html == self.html }).compactMap({ $0.trees[url] }).first {
            // A folder just hidden goes at once: the list another listing has, less what this one hides.
            trees[url] = other.leavingOut(Set(hidden.map(\.path))) ?? FolderNode(url: url, children: [])
        }
        if watchers[url] == nil {
            watchers[url] = FolderWatcher(url, ignoring: hidden.map(\.path), json: json, html: html) { [weak self] in MainActor.assumeIsolated { self?.changed(url) } }
        }
        scan(url)
    }

    /// The paths of the hidden folders that are in this one, in order: what its record is kept under.
    private func hidden(in url: URL) -> [String] {
        hidden.filter { $0.isInside(url) }.map(\.path).sorted()
    }

    /// Something in the folder changed. One scan follows, however many changes there were, and not sooner
    /// after the last than ten times what that one took (two seconds at least).
    private func changed(_ url: URL) {
        if scanning.contains(url) {
            changedMeanwhile.insert(url)
            return
        }
        let wait = (notBefore[url] ?? .distantPast).timeIntervalSinceNow
        guard wait > 0 else { return scan(url) }
        guard putOff.insert(url).inserted else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.putOff.remove(url) != nil, self.shown.contains(url) else { return }
                self.scan(url)
            }
        }
    }

    func scan(_ url: URL) {
        guard scanning.insert(url).inserted else { return }
        scans[url, default: 0] += 1
        let started = Date()
        let json = json, html = html, hidden = hidden, keep = MadeFolders.all
        Task {
            let (tree, changed) = await Task.detached { () -> (FolderNode, [String: Character]) in
                // The scan says which repositories it met, so they aren't looked for a second time.
                let listing = FolderScan.listing(url, json: json, html: html, hidden: hidden, keep: keep)
                // A file in a hidden folder has no row to mark, and mustn't put a dot on the folders above it.
                // (Marks go by a file's standardized path, so the folders are put the same way.)
                let inside = hidden.map { $0.standardizedFileURL.path + "/" }
                let marks = Git.status(of: listing.repositories, json: json, html: html).filter { mark in !inside.contains { mark.key.hasPrefix($0) } }
                return (listing.tree, marks)
            }.value
            scanning.remove(url)
            notBefore[url] = Date().addingTimeInterval(max(2, Date().timeIntervalSince(started) * 10))
            // A folder forgotten while it was being scanned stays forgotten.
            guard shown.contains(url) else { return }
            if trees[url] != tree { trees[url] = tree }
            // Written when it isn't what this listing last read or wrote: the list changed, or the record
            // was another listing's, or there was none.
            if recorded[url] != tree {
                recorded[url] = tree
                SidebarRecord.write(tree, for: url, json: json, html: html, hidden: self.hidden(in: url))
            }
            statusByFolder[url] = changed
            let merged = statusByFolder.values.reduce(into: [String: Character]()) { $0.merge($1) { _, new in new } }
            if merged != status { status = merged }
            refreshUnread()
            if changedMeanwhile.remove(url) != nil { self.changed(url) }
        }
    }

    /// Forgets a folder: its list in memory and its watch. What it held stays on record.
    func forget(_ url: URL) {
        shown.remove(url)
        trees[url] = nil
        watchers[url] = nil
        statusByFolder[url] = nil
        scans[url] = nil
        notBefore[url] = nil
        recorded[url] = nil
    }
}

/// What one sidebar lists: which folders, through which listing. It lets go of them when either changes
/// and when the sidebar goes.
@MainActor
final class SidebarHold {
    private var listing: FolderTrees?
    private var folders: [URL] = []

    /// Holds these folders in this listing, then lets go of what was held before. In that order, so a
    /// folder in both is never forgotten in between.
    func take(_ new: [URL], from trees: FolderTrees?) {
        for folder in new { trees?.hold(folder) }
        for folder in folders { listing?.release(folder) }
        listing = new.isEmpty ? nil : trees
        folders = new
    }
}

private extension FolderNode {
    /// The tree without the folders at these paths, and without the folders that leaves empty.
    func leavingOut(_ hidden: Set<String>) -> FolderNode? {
        guard let children else { return self }
        if hidden.contains(url.path) { return nil }
        let kept = children.compactMap { $0.leavingOut(hidden) }
        return kept.isEmpty ? nil : FolderNode(url: url, children: kept)
    }
}

/// Watches a folder and everything under it, and says when something there has changed that the sidebar
/// would show: once for all the changes of a second. Changes that can't alter the list or its marks aren't
/// said (`FolderScan.matters`), nor are changes inside the folders at `ignoring`: a build would otherwise
/// have the whole folder scanned every few seconds for as long as it runs. Nil if the watch can't be started.
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: () -> Void
    private let ignoring: [String]
    private let root: String
    private let json: Bool
    private let html: Bool

    init?(_ url: URL, ignoring: [String] = [], json: Bool = false, html: Bool = false, onChange: @escaping () -> Void) {
        self.onChange = onChange
        self.ignoring = ignoring.map { $0 + "/" }
        self.root = url.path
        self.json = json
        self.html = html
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            // The system names each file and folder that changed. A change that says to look again at
            // everything under a folder, or that the watched folder itself moved, is never passed over.
            let whole = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
                               | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)
            let restructure = UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed)
            let passedOver = (0..<count).allSatisfy { index in
                guard flags[index] & whole == 0 else { return false }
                let path = String(cString: paths[index])
                if watcher.ignoring.contains(where: { (path.hasSuffix("/") ? path : path + "/").hasPrefix($0) }) { return true }
                return !FolderScan.matters(path, under: watcher.root, isFolder: flags[index] & UInt32(kFSEventStreamEventFlagItemIsDir) != 0,
                                           restructured: flags[index] & restructure != 0, json: watcher.json, html: watcher.html)
            }
            if !passedOver { watcher.onChange() }
        }
        // However many changes matter (a file, a folder moved, changes the system lost count of), the answer is one scan.
        guard let stream = FSEventStreamCreate(nil, callback, &context, [url.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0,
                                               FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagFileEvents)) else { return nil }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

/// What each sidebar folder held when it was last scanned, kept in the app's caches so a window can show it
/// the moment it opens, at launch too, while the folder is scanned again. Only names and places: no contents.
enum SidebarRecord {
    static func file(for url: URL, json: Bool = false, html: Bool = false) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let name = SHA256.hash(data: Data(url.standardizedFileURL.path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName, isDirectory: true)
            .appendingPathComponent("Sidebar", isDirectory: true).appendingPathComponent(name + (json ? "-with-json" : "") + (html ? "-with-html" : "") + ".json")
    }

    /// One record a folder and kind of listing, with the hidden folders it was made without: the last
    /// listing to write it has it, and one that hides other folders starts without a record.
    private struct Saved: Codable {
        var hidden: [String]
        var tree: FolderNode
    }

    static func read(_ url: URL, json: Bool = false, html: Bool = false, hidden: [String] = []) -> FolderNode? {
        guard let data = try? Data(contentsOf: file(for: url, json: json, html: html)), let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.tree.url == url, saved.hidden == hidden else { return nil }
        return saved.tree
    }

    static func write(_ tree: FolderNode, for url: URL, json: Bool = false, html: Bool = false, hidden: [String] = []) {
        let file = file(for: url, json: json, html: html)
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(Saved(hidden: hidden, tree: tree)).write(to: file, options: .atomic)
        }
    }
}

/// Opens a file picked in the sidebar.
@MainActor
enum SidebarOpen {
    /// The sidebar for a window being opened, by its file; nil is a new blank page. The window takes it as it appears.
    /// (Not private: the checks open windows with their folders this way.)
    static var handoff: [URL?: WindowTabs.Sidebar] = [:]

    static func take(_ url: URL?) -> WindowTabs.Sidebar? {
        handoff.removeValue(forKey: url)
    }

    /// A new window with the workspace's folders and a blank page, which the first file picked replaces.
    static func openWorkspace(_ workspace: Workspace) {
        handoff[nil] = WindowTabs.Sidebar(shown: true, workspace: workspace)
        // New pages open as tabs here; a workspace gets a window of its own. Moving the tab out afterwards closed
        // the sidebar it had just opened.
        let tabbing = NSWindow.allowsAutomaticWindowTabbing
        NSWindow.allowsAutomaticWindowTabbing = false
        defer { NSWindow.allowsAutomaticWindowTabbing = tabbing }
        do {
            _ = try NSDocumentController.shared.openUntitledDocumentAndDisplay(true)
        } catch {
            handoff[nil] = nil
            NSApp.presentError(error)
        }
    }

    /// AppKit needs the target of a symbolic link when checking or opening a document.
    static func documentURL(_ url: URL) -> URL {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true ? url.resolvingSymlinksInPath() : url
    }

    /// A window of its own for a file, with this sidebar: how the From agents window is made. `made` has the
    /// window, or nil when the file didn't open.
    static func openWindow(_ url: URL, sidebar: WindowTabs.Sidebar, made: @escaping (NSWindow?) -> Void = { _ in }) {
        // As `open`: a link to a file is opened as its file, and a file open already comes forward where it is,
        // its window not taken out of its tabs nor made this one (AppKit hands back the open document).
        let url = documentURL(url)
        if let open = NSDocumentController.shared.document(for: url) {
            open.showWindows()
            return made(nil)
        }
        handoff[url] = sidebar
        // Not a tab of the window in front, as `openWorkspace`'s isn't.
        let tabbing = NSWindow.allowsAutomaticWindowTabbing
        NSWindow.allowsAutomaticWindowTabbing = false
        openDocument(url) { document, error in
            NSWindow.allowsAutomaticWindowTabbing = tabbing
            guard let document else {
                handoff[url] = nil
                if let error { NSApp.presentError(error) }
                return made(nil)
            }
            let new = document.windowControllers.first?.window
            // Made a tab anyway, if the window came after the setting was back: taken out.
            if let new, let joined = new.tabGroup, joined.windows.count > 1 {
                joined.removeWindow(new)
                new.makeKeyAndOrderFront(nil)
            }
            made(new)
        }
    }

    /// Opens a file as a new document window (`NSDocumentController.shared.openDocument` in the app;
    /// the checks substitute an off-screen document).
    static var openDocument: (URL, @escaping (NSDocument?, Error?) -> Void) -> Void = { url, done in
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, error in
            done(document, error)
        }
    }

    /// Newly created files (e.g. from a template) that should open in Edit even when non-empty.
    private static var openInEdit: Set<String> = []

    static func markOpenInEdit(_ url: URL) {
        openInEdit.insert(url.standardizedFileURL.resolvingSymlinksInPath().path)
    }

    static func consumeOpenInEdit(_ url: URL) -> Bool {
        openInEdit.remove(url.standardizedFileURL.resolvingSymlinksInPath().path) != nil
    }

    /// Opens a file just made in the sidebar: in a tab after this one when this tab holds a file or has
    /// anything in it, otherwise in this blank Untitled tab. Newly made files always open in Edit.
    @discardableResult
    static func openNewFile(_ url: URL, from window: NSWindow?, current: URL? = nil, hasText: Bool = false) -> Bool {
        markOpenInEdit(url)
        return open(url, from: window, newTab: current != nil || hasText)
    }

    /// Sidebar picks reuse only a blank Untitled tab. Links and Folder Review can navigate a named tab in place.
    /// An already-open file always comes forward. Returns true only when this tab took the file.
    /// `sidebar` is the new tab's, where the window's may not be known yet (the From agents window just made).
    /// `done` is called once the file is there, or couldn't be opened.
    @discardableResult
    static func open(_ url: URL, from window: NSWindow?, newTab: Bool, replaceNamed: Bool = false, sidebar: WindowTabs.Sidebar? = nil,
                     done: @escaping () -> Void = {}) -> Bool {
        let url = documentURL(url)
        let controller = NSDocumentController.shared
        if let open = controller.document(for: url) {
            open.showWindows()
            done()
            return false
        }
        if !newTab, let old = window.flatMap({ controller.document(for: $0) }),
           !old.isDocumentEdited, old.fileURL == nil || replaceNamed {
            defer { done() }
            do {
                try show(url, in: old)
                return true
            } catch {
                _ = consumeOpenInEdit(url)
                NSApp.presentError(error)
                return false
            }
        }
        let scrollY = SidebarScroll.offset(in: window)
        handoff[url] = WindowTabs.sidebar(of: window) ?? sidebar
        openDocument(url) { document, error in
            defer { done() }
            guard let document else {
                handoff[url] = nil
                _ = consumeOpenInEdit(url)
                if let error { NSApp.presentError(error) }
                return
            }
            guard let new = document.windowControllers.first?.window else { return }
            DispatchQueue.main.async { SidebarScroll.restore(scrollY, in: new) }
            guard let window else { return }
            if let group = window.tabGroup, group.windows.contains(window) {
                // The new window is the tab just after this one. If the Mac's "prefer tabs" setting already tabbed
                // it, here or in the window in front (the From agents window opens files from the background),
                // it's taken out of those tabs first.
                if let joined = new.tabGroup, joined === group || joined.windows.count > 1 { joined.removeWindow(new) }
                new.tabbingIdentifier = window.tabbingIdentifier
                guard let index = group.windows.firstIndex(of: window) else { return }
                group.insertWindow(new, at: index + 1)
                group.selectedWindow = new
            } else {
                window.addTabbedWindow(new, ordered: .above)
                new.tabGroup?.selectedWindow = new
            }
        }
        return false
    }

    /// Files just picked for a tab, until their page has taken them (`DocumentChrome`): a picked file opens for
    /// reading, as it did in a window of its own, while a page saved under a name stays as it is.
    static var picked: Set<URL> = []

    /// Points a window's document at another file, so the window, its tab and its sidebar stay as they are and
    /// only the page changes. (A new window in the old one's place was a tab too many for a moment, and a
    /// sidebar that closed and opened: the tabs jumped and the sidebar jittered at every file picked.)
    /// The page follows the document: `DocumentChrome` loads it when the document's file or contents change.
    private static func show(_ url: URL, in document: NSDocument) throws {
        let type = try NSDocumentController.shared.typeForContents(of: url)
        try document.revert(toContentsOf: url, ofType: type)
        picked.insert(url)
        document.fileURL = url
        document.fileType = type
        document.fileModificationDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        // A blank page that became a file is no draft to ask about at closing.
        document.isDraft = false
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }
}

/// A new document has a new sidebar List. Carry its scroll offset across when replacing a window.
@MainActor
enum SidebarScroll {
    static func offset(in window: NSWindow?) -> CGFloat? {
        fileList(in: window?.contentView)?.contentView.bounds.minY
    }

    static func restore(_ y: CGFloat?, in window: NSWindow?) {
        guard let y, let scroll = fileList(in: window?.contentView), let document = scroll.documentView else { return }
        let bottom = max(0, document.bounds.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(y, bottom)))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// The file list: the window's one List, an outline view in a scroll view. The page and the Outline have scroll
    /// views of their own, and the page's comes first in the window's views (`checkSidebarScrollInDocumentWindow`).
    private static func fileList(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView, scroll.documentView is NSTableView { return scroll }
        return view.subviews.lazy.compactMap { fileList(in: $0) }.first
    }
}

/// The folders a workspace hides, each to be shown again. In the File menu, and on an added folder's own
/// menu for the ones inside it.
struct HiddenFoldersMenu: View {
    let hidden: [(url: URL, name: String)]
    let show: ([URL]) -> Void

    var body: some View {
        Menu("Hidden Folders") {
            ForEach(hidden, id: \.url) { folder in
                Button("Show \(folder.name)") { show([folder.url]) }
            }
            Divider()
            Button("Show All") { show(hidden.map(\.url)) }
        }
        .disabled(hidden.isEmpty)
    }
}

struct FolderSidebar: View {
    @Binding var workspace: Workspace
    /// The search field's text, which narrows the list by folder, then file (FolderScan.filter).
    @Binding var query: String
    var current: URL?
    /// Bumped by Edit → Find in Sidebar, to put the caret in the search field.
    var searchRequests: Int
    /// This tab's page, for New File… deciding whether to take a blank Untitled tab (`page.hasText`).
    var page: PageController? = nil
    /// Opens the window's Save Workspace sheet, optionally switching to another workspace once saved.
    var onSaveWorkspace: ((Workspace?) -> Void)? = nil

    var body: some View {
        // This workspace's folders as it lists them: with their JSON files or without, less what it hides.
        FolderList(workspace: $workspace, query: $query, current: current, searchRequests: searchRequests,
                   page: page, onSaveWorkspace: onSaveWorkspace,
                   trees: FolderTrees.listing(json: workspace.includeJSON, html: workspace.includeHTML, hidden: workspace.hidden))
    }
}

/// Distinguishes a row in the Pinned section from the same file's row in the folder tree below.
enum SidebarRowID: Hashable {
    case pinned(URL)
    case item(URL)

    var url: URL {
        switch self {
        case .pinned(let url), .item(let url): url
        }
    }

    static func shownCurrent(for current: URL?, selection: SidebarRowID?, isVisible: (URL) -> Bool, shownPinned: [URL]) -> SidebarRowID? {
        guard let current else { return nil }
        let key = current.standardizedFileURL.resolvingSymlinksInPath().path
        if case .pinned(let pinned) = selection,
           pinned.standardizedFileURL.resolvingSymlinksInPath().path == key,
           shownPinned.contains(pinned) {
            return .pinned(pinned)
        }
        if isVisible(current) { return .item(current) }
        if let pinned = shownPinned.first(where: { $0.standardizedFileURL.resolvingSymlinksInPath().path == key }) {
            return .pinned(pinned)
        }
        return nil
    }
}

private struct FolderList: View {
    @Binding var workspace: Workspace
    @Binding var query: String
    var current: URL?
    var searchRequests: Int
    var page: PageController?
    var onSaveWorkspace: ((Workspace?) -> Void)?
    @ObservedObject var trees: FolderTrees
    @ObservedObject private var app = AppState.shared
    @State private var held = SidebarHold()
    /// The highlighted row. It follows the click, then goes back to this window's file, since a click that opens
    /// another tab would otherwise leave that row highlighted here, and clicking it again would do nothing.
    @State private var selection: SidebarRowID?
    /// A folder to bring into view and select: see `Workspace.add`.
    @State private var reveal: URL?
    /// Folders closed while searching. Every match starts open, and the folders' own open state is left alone.
    @State private var closedWhileSearching: Set<URL> = []
    /// Bumped when the app activates so missing or restored pinned files outside watched folders refresh.
    @State private var pinRefresh = 0
    /// Cached Markdown templates from `app.templatesFolder`, refreshed on appear, folder change, and app activation.
    @State private var cachedTemplates: [Templates.Item] = []
    @FocusState private var fieldFocused: Bool
    @FocusState private var listFocused: Bool
    /// The window this list is in, which is where what it opens goes. Not the key window: after New File…'s
    /// dialog there was none, and the file opened in a window of its own with no sidebar (seen on the test Mac,
    /// 2026-12-09); a right-click in a window behind leaves another window the key one.
    @State private var here = InWindow()
    private var window: NSWindow? { here.view?.window ?? NSApp.keyWindow }
    /// The window's Save Workspace sheet, for the + menu.
    @FocusedValue(\.saveWorkspace) private var saveWorkspace

    var body: some View {
        VStack(spacing: 0) {
            if let title = WorkspaceMenu.title(for: workspace) { workspaceHeader(title) }
            if !workspace.folders.isEmpty || !shownPinned.isEmpty { searchField }
            ScrollViewReader { proxy in
                // Every row is selectable, folders and pinned files too, tagged distinctly so a pinned file
                // that is also in the folder tree never shares a row identity.
                List(selection: Binding(get: { selection }, set: { row in
                    selection = row
                    // Arrow keys only move the highlight. A click opens a file, as Return does; a folder's row
                    // opens and closes it by its own tap (FolderRow), which still works once it's highlighted.
                    guard NSApp.currentEvent?.type != .keyDown else { return }
                    // ⌘-click keeps even a blank Untitled tab.
                    // Opened in this tab, the row keeps the highlight: `shownCurrent` here is still the file before.
                    if let row, !isFolderRow(row), open(row.url, newTab: NSApp.currentEvent?.modifierFlags.contains(.command) == true) { return }
                    DispatchQueue.main.async { selection = shownCurrent }
                })) {
                    if inFiles, searching {
                        results
                    } else {
                        if !shownPinned.isEmpty {
                            Section("Pinned") {
                                ForEach(shownPinned, id: \.self) { url in
                                    PinnedRow(url: url, folder: workspace.pinnedFolder(of: url), selected: selection == .pinned(url)) {
                                        workspace.unpin(url)
                                    }
                                    .tag(SidebarRowID.pinned(url))
                                    .id(SidebarRowID.pinned(url))
                                }
                            }
                            .collapsible(false)
                        }
                        roots
                    }
                }
                .listStyle(.sidebar)
                .background(NoListHighlight(row: selection?.url, here: here))
                .focused($listFocused)
                .onKeyPress(keys: [.return]) { press in
                    let here = open(selection?.url, newTab: press.modifiers.contains(.command))
                    // A folder keeps the highlight, so Return can close it again; so does a file now in this tab.
                    if !here, let selection, !isFolderRow(selection) { DispatchQueue.main.async { self.selection = shownCurrent } }
                    return .handled
                }
                .onChange(of: listFocused) { _, focused in if !focused { selection = shownCurrent } }
                // A click can replace the window, and the new one's list starts at the top.
                .onAppear {
                    selection = shownCurrent
                    if let target = shownCurrent { proxy.scrollTo(target) }
                }
                .onChange(of: current) { _, _ in selection = shownCurrent }
                // A folder added that was already listed inside another: its row, in view and selected. The list
                // takes the keyboard, or the selection goes back to the open file. Next turn, once its row is there.
                .onReceive(NotificationCenter.default.publisher(for: Workspace.alreadyListed)) { reveal = $0.object as? URL }
                .onChange(of: reveal) { _, folder in
                    guard let folder else { return }
                    DispatchQueue.main.async {
                        reveal = nil
                        // Only where it was added: that workspace has it unfolded by now.
                        guard workspace.expanded.contains(folder) else { return }
                        for root in workspace.folders where folder.isInside(root) { trees.scan(root) }
                        listFocused = true
                        selection = .item(folder)
                        proxy.scrollTo(SidebarRowID.item(folder), anchor: .center)
                    }
                }
                // The list can appear before its folders are read (the sidebar shown again, a folder just added):
                // the open file's row is highlighted once it's there.
                .onChange(of: shownCurrent) { _, now in if selection == nil { selection = now } }
                // A highlighted row stays on screen even inside a folder that just closed.
                .onChange(of: workspace.expanded) { _, _ in keepHighlightInView() }
                .onChange(of: workspace.pinned) { _, _ in keepHighlightInView() }
                .onChange(of: closedWhileSearching) { _, _ in keepHighlightInView() }
                .overlay {
                    if workspace.folders.isEmpty && shownPinned.isEmpty {
                        ContentUnavailableView {
                            Label("No Folders", systemImage: "folder")
                        } description: {
                            Text("Add a folder to list its Markdown files here.")
                        } actions: {
                            // A file opened on its own: its folder is the one to add. One button above the other, so
                            // a long folder name fits the sidebar.
                            VStack(spacing: 8) {
                                if let folder = Workspace.folder(of: current) {
                                    Button { workspace.add([folder]) } label: {
                                        Text("Add “\(folder.lastPathComponent)”").lineLimit(1).truncationMode(.middle)
                                    }
                                    .help(folder.path)
                                }
                                Button("Add Folder…") {
                                    let urls = Workspace.chooseFolders()
                                    workspace.add(urls)
                                }
                            }
                            .frame(maxWidth: 200)
                        }
                    } else if inFiles, searching {
                        if found.isEmpty, searched == query { ContentUnavailableView("No Matches Inside Files", systemImage: "doc.text.magnifyingglass", description: Text("Nothing in these folders' files has “\(query)”.")) }
                    } else if searching, shown.isEmpty && shownPinned.isEmpty {
                        ContentUnavailableView.search(text: query)
                    }
                }
            }
        }
        .onAppear { cachedTemplates = Templates.list(in: app.templatesFolder) }
        .onChange(of: app.templatesFolder) { _, folder in cachedTemplates = Templates.list(in: folder) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            pinRefresh += 1
            cachedTemplates = Templates.list(in: app.templatesFolder)
        }
        .onChange(of: trees.trees) { _, _ in pinRefresh += 1 }
        .preference(key: FileListHeight.self, value: fullHeight)
        // Search in Files: the folders' files read off the main thread, a moment after the typing stops, and again
        // when the files listed change.
        .task(id: [AnyHashable(inFiles && searching ? query : ""), AnyHashable(inFiles && searching ? listedFiles : [])]) {
            guard inFiles, searching else { found = []; searched = ""; return }
            try? await Task.sleep(for: .milliseconds(200))
            let (query, files) = (query, listedFiles)
            let result = await Task.detached(priority: .userInitiated) { ContentSearch.search(query, in: files) }.value
            guard !Task.isCancelled else { return }
            found = result
            searched = query
        }
        .onChange(of: query) { _, _ in
            closedWhileSearching = []
            keepHighlightInView()
        }
        // The field may only now be appearing, with the sidebar it opened.
        .onChange(of: searchRequests) { _, _ in DispatchQueue.main.async { fieldFocused = true } }
        // A folder added, or another listing of the same folders: Include JSON Files turned on or off, a
        // folder hidden or shown again.
        .onChange(of: [AnyHashable(workspace.folders), AnyHashable(ObjectIdentifier(trees))], initial: true) { _, _ in
            held.take(workspace.folders, from: trees)
        }
        .onDisappear { held.take([], from: nil) }
    }

    private static let workspaceHeaderHeight: CGFloat = 28

    private func workspaceHeader(_ title: String) -> some View {
        let rows = WorkspaceMenu.rows(for: workspace, saved: app.workspaces)
        return HStack(spacing: 0) {
            WorkspaceHeaderMenu(title: title, rows: rows, onPick: handleWorkspaceMenu)
                .frame(height: WorkspaceHeaderButton.height)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .frame(height: Self.workspaceHeaderHeight)
    }

    private func handleWorkspaceMenu(_ row: WorkspaceMenu.Row) {
        switch row {
        case .saved(let name, _):
            if let target = app.workspaces.first(where: { $0.name == name }) { switchInPlace(to: target) }
        case .divider:
            break
        case .newWorkspace:
            if let made = Workspace.promptNew() { switchInPlace(to: made, saveTarget: true) }
        case .saveWorkspace(let enabled):
            if enabled { requestSave(thenSwitchTo: nil) }
        case .rename(let name):
            if let next = Workspace.askRename(from: name, existing: app.workspaces), next != name {
                app.renameWorkspace(from: name, to: next)
            }
        case .delete(let name):
            guard Workspace.confirm("Delete the workspace “\(name)”?",
                                    "Any window showing it closes. Its folders and files stay where they are.",
                                    button: "Delete") else { return }
            app.deleteWorkspace(named: name)
        }
    }

    private func requestSave(thenSwitchTo next: Workspace?) {
        if let onSaveWorkspace {
            onSaveWorkspace(next)
        } else {
            saveWorkspace?()
        }
    }

    private func switchInPlace(to target: Workspace, saveTarget: Bool = false) {
        guard workspace != target else { return }
        if WorkspaceSwitch.needsPrompt(from: workspace, to: target) {
            switch WorkspaceSwitch.askUnsaved(switchingTo: target.name ?? "that workspace") {
            case .save:
                requestSave(thenSwitchTo: target)
                return
            case .dontSave:
                break
            case .cancel:
                return
            }
        }
        if saveTarget { app.saveWorkspace(target) }
        query = ""
        workspace = target
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(inFiles ? "Search inside files" : "Search folders and files", text: $query)
                .textFieldStyle(.plain)
                .focused($fieldFocused)
                // Return opens the first match; ↓ goes down into the list.
                .onSubmit {
                    if inFiles, let first = found.first, let hit = first.hits.first { return open(first.file, line: hit.line) }
                    open(shownPinned.first ?? shown.lazy.compactMap(\.firstFile).first, newTab: NSApp.currentEvent?.modifierFlags.contains(.command) == true)
                }
                .onKeyPress(.downArrow) {
                    // While searching every match is open, so the first is in view; otherwise the open file is.
                    selection = searching
                        ? (shownPinned.first.map(SidebarRowID.pinned) ?? shown.lazy.compactMap(\.firstFile).first.map(SidebarRowID.item))
                        : shownCurrent
                    listFocused = true
                    return .handled
                }
                .onExitCommand { query = "" }
            if !query.isEmpty {
                Button { query = "" } label: { Label("Clear Search", systemImage: "xmark.circle.fill") }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Clear (Esc)")
            }
            Toggle(isOn: $inFiles) { Label("Search Inside Files", systemImage: "doc.text.magnifyingglass") }
                .toggleStyle(.button)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(inFiles ? Color.accentColor : .secondary)
                .help(inFiles ? "Searching inside the files (⇧⌘F); click to search their names" : "Search inside the files (⇧⌘F)")
            // The File menu's Include JSON Files and Include HTML Files, where the list is.
            Menu {
                Section("List Beside Markdown") {
                    Toggle("JSON Files", isOn: $workspace.includeJSON)
                    Toggle("HTML Files", isOn: $workspace.includeHTML)
                }
            } label: {
                Label("File Kinds", systemImage: workspace.includeJSON || workspace.includeHTML
                      ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            }
            .labelStyle(.iconOnly)
            .accessibilityLabel("File Kinds")
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(.secondary)
            .help("List JSON or HTML files too")
            // The plus the owner looked for (2026-12-09): the File menu's Add Folder and Save Workspace are here
            // too, where the folders are.
            Menu {
                Button("New File…") { newFileFolder.map(newFile(in:)) }
                    .disabled(newFileFolder == nil)
                TemplateMenu(templates: templates, enabled: newFileFolder != nil,
                             pick: { template in newFileFolder.map { newFile(in: $0, from: template) } },
                             chooseFolder: chooseTemplatesFolder)
                Button("New Folder…") { newFileFolder.map(newFolder(in:)) }
                    .disabled(newFileFolder == nil)
                Divider()
                Button("Add Folder…") { workspace.add(Workspace.chooseFolders()) }
                Button("Save Workspace…") { requestSave(thenSwitchTo: nil) }
                    .disabled(workspace.folders.isEmpty)
            } label: {
                Label("Add", systemImage: "plus")
            }
            .labelStyle(.iconOnly)
            .accessibilityLabel("Add")
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(.secondary)
            .help("New file or folder, another folder for the sidebar, or save these folders as a workspace")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.1)))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Whether the field searches inside the files (⇧⌘F) or their names (⌥⌘F). One choice for every sidebar,
    /// so a match opened in another window shows there too.
    @AppStorage(SidebarSearch.inFiles, store: .hashbrown) private var inFiles = false
    /// What Search in Files found, and the search it's for.
    @State private var found: [ContentSearch.FileHits] = []
    @State private var searched = ""

    /// Every file the sidebar lists, folder by folder, closed folders' too.
    private var listedFiles: [URL] {
        workspace.folders.flatMap { trees.trees[$0]?.files ?? [] }
    }

    /// The lines Search in Files found, under the file each is in.
    private var results: some View {
        ForEach(found, id: \.file) { file in
            Section {
                ForEach(file.hits, id: \.line) { hit in
                    Button { open(file.file, line: hit.line) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(String(hit.line))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(minWidth: 26, alignment: .trailing)
                            Text(hit.text).lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Line \(hit.line): \(hit.text)")
                }
            } header: {
                Text(file.file.lastPathComponent).help(file.file.path)
            }
        }
    }

    /// Open a search hit like any other sidebar file. The current file just scrolls.
    private func open(_ url: URL, line: Int) {
        Anchors.pending[url.standardizedFileURL] = .line(line)
        open(url, newTab: NSApp.currentEvent?.modifierFlags.contains(.command) == true)
        NotificationCenter.default.post(name: Anchors.arrived, object: nil)
    }

    @Environment(\.sidebarRowSize) private var rowSize

    /// The list's height with every row it shows on screen: the search field, the list's own top and bottom
    /// margins, and its rows at the system's sidebar size (measured on macOS 27: 24, 32 and 40 points). With no
    /// folders, or no match for the search, the room the note saying so takes.
    private var fullHeight: CGFloat {
        if inFiles, searching { return .infinity }
        let hasItems = !workspace.folders.isEmpty || !shownPinned.isEmpty
        guard hasItems, !(searching && shown.isEmpty && shownPinned.isEmpty) else { return 220 }
        func rows(_ node: FolderNode) -> Int {
            guard let children = node.children, isOpen(node.url) else { return 1 }
            return 1 + children.reduce(0) { $0 + rows($1) }
        }
        let pinnedCount = shownPinned.isEmpty ? 0 : 1 + shownPinned.count
        let count = shown.reduce(pinnedCount) { $0 + rows($1) }
        let header: CGFloat = WorkspaceMenu.title(for: workspace) == nil ? 0 : Self.workspaceHeaderHeight
        return header + 38 + 20 + CGFloat(count) * (rowSize == .small ? 24 : rowSize == .large ? 40 : 32)
    }

    /// Pinned files present on disk right now, filtered by name when searching by name.
    private var shownPinned: [URL] {
        _ = pinRefresh
        return workspace.visiblePinned(matching: inFiles ? "" : query)
    }

    /// The added folders, cut down to what the search matches.
    private var shown: [FolderNode] {
        workspace.folders.compactMap { folder in
            let tree = trees.trees[folder] ?? FolderNode(url: folder, children: [])
            return searching ? FolderScan.filter(tree, query: query) : tree
        }
    }

    private var templates: [Templates.Item] {
        cachedTemplates
    }

    private func chooseTemplatesFolder() {
        if let picked = Templates.chooseFolder(startingAt: app.templatesFolder) {
            app.templatesFolder = picked
        }
    }

    private var roots: some View {
        let selectedItem: URL? = if case .item(let url) = selection { url } else { nil }
        let currentTemplates = templates
        return ForEach(shown) { node in
            FolderRow(node: node, trees: trees, opened: searching ? $closedWhileSearching : $workspace.expanded, listsClosed: searching,
                      open: { open($0, newTab: $1) }, hide: { workspace.hidden.insert($0) },
                      newFile: { newFile(in: $0) }, newFileFromTemplate: { newFile(in: $0, from: $1) },
                      templates: currentTemplates, chooseTemplatesFolder: chooseTemplatesFolder,
                      newFolder: { newFolder(in: $0) },
                      review: { page?.folderReview = FolderReview($0, hidden: workspace.hidden) },
                      isPinned: { workspace.isPinned($0) }, togglePin: { workspace.togglePin($0) },
                      remove: { workspace.remove(node.url) },
                      hiddenInside: workspace.hiddenByName.filter { $0.url.isInside(node.url) }, show: { workspace.hidden.subtract($0) }, selected: selectedItem)
        }
    }

    /// Where the +'s New File… goes: the highlighted folder or the highlighted file's, else the first one added.
    private var newFileFolder: URL? {
        if case .item(let row) = selection,
           let folder = shown.lazy.compactMap({ $0.path(to: row) }).first?.last(where: { $0.children != nil })?.url {
            return folder
        }
        return workspace.folders.first
    }

    /// New File…: makes the file, unfolds the folders on the way to it, and opens it in a new tab unless this
    /// tab is a blank Untitled page.
    private func newFile(in folder: URL) {
        guard let file = Workspace.newFile(in: folder) else { return }
        openCreated(file, in: folder)
    }

    private func newFile(in folder: URL, from template: URL) {
        guard let file = Workspace.newFile(in: folder, from: template) else { return }
        openCreated(file, in: folder)
    }

    private func openCreated(_ file: URL, in folder: URL) {
        unfold(from: folder, to: file.deletingLastPathComponent())
        if SidebarOpen.openNewFile(file, from: window, current: current, hasText: page?.hasText == true) {
            selection = .item(file)
        }
    }

    /// New Folder…: makes the folder and unfolds the folders on the way to it.
    private func newFolder(in folder: URL) {
        guard let made = Workspace.newFolder(in: folder) else { return }
        unfold(from: folder, to: made.deletingLastPathComponent())
    }

    /// Unfolds `folder` and the folders from it down to `last`, and lists them again now: the watch would,
    /// but only once the wait after the last scan is over, seconds in a big folder.
    private func unfold(from folder: URL, to last: URL) {
        workspace.unfold(from: folder, to: last)
        for root in workspace.folders where folder.path == root.path || folder.isInside(root) { trees.scan(root) }
    }

    /// Opens a file. A folder's row opens and closes the folder instead.
    /// Whether the file is now this tab's: then its row keeps the highlight.
    @discardableResult
    private func open(_ url: URL?, newTab: Bool) -> Bool {
        guard let url else { return false }
        if isFolder(url) {
            if searching { closedWhileSearching.formSymmetricDifference([url]) } else { workspace.expanded.formSymmetricDifference([url]) }
        } else if url != current {
            return SidebarOpen.open(url, from: window, newTab: newTab || current != nil || page?.hasText == true)
        }
        return false
    }

    private func isFolderRow(_ row: SidebarRowID) -> Bool {
        if case .item(let url) = row { return isFolder(url) }
        return false
    }

    private func isFolder(_ url: URL) -> Bool {
        shown.lazy.compactMap { $0.path(to: url) }.first?.last?.children != nil
    }

    private func isOpen(_ folder: URL) -> Bool {
        searching ? !closedWhileSearching.contains(folder) : workspace.expanded.contains(folder)
    }

    /// Whether a row is on screen: listed, and not inside a closed folder.
    private func isVisible(_ url: URL) -> Bool {
        guard let path = shown.lazy.compactMap({ $0.path(to: url) }).first else { return false }
        return path.dropLast().allSatisfy { isOpen($0.url) }
    }

    private func isVisibleRow(_ row: SidebarRowID) -> Bool {
        switch row {
        case .pinned(let url): shownPinned.contains(url)
        case .item(let url): isVisible(url)
        }
    }

    /// This window's file, for the highlight, unless a closed folder hides it.
    private var shownCurrent: SidebarRowID? {
        SidebarRowID.shownCurrent(for: current, selection: selection, isVisible: isVisible, shownPinned: shownPinned)
    }

    private func keepHighlightInView() {
        if selection.map(isVisibleRow) != true { selection = shownCurrent }
    }
}

/// The sidebar's workspace switcher button: the workspace name starts aligned with the search field's left edge
/// and its chevron sits directly after it, whatever the name's length. AppKit's own label, chevron and `NSMenu`
/// so SwiftUI's borderless `Menu` (`NSPopUpButton`) doesn't centre short names or place the chevron before them.
final class WorkspaceHeaderButton: NSView {
    static let height: CGFloat = 24
    static let inset: CGFloat = 4
    private static let gap: CGFloat = 3

    let titleLabel = NSTextField(labelWithString: "")
    let chevronView = NSImageView()
    var title = "" { didSet { syncTitle() } }
    var rows: [WorkspaceMenu.Row] = []
    var onPick: (WorkspaceMenu.Row) -> Void = { _ in }
    var presentMenu: (NSMenu, NSPoint, NSView) -> Void = { $0.popUp(positioning: nil, at: $1, in: $2) }

    private var hovered = false
    private var menuOpen = false
    private var tracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    // Never steal the caret from the page on a mouse click; keep keyboard focus only under Full Keyboard Access, as NSButton does.
    override var acceptsFirstResponder: Bool {
        NSApp.currentEvent?.type != .leftMouseDown && NSApp.isFullKeyboardAccessEnabled
    }

    init() {
        super.init(frame: .zero)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.usesSingleLineMode = true
        titleLabel.cell?.truncatesLastVisibleLine = true
        titleLabel.setAccessibilityElement(false)

        chevronView.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        chevronView.contentTintColor = .secondaryLabelColor
        chevronView.imageScaling = .scaleNone
        chevronView.setAccessibilityElement(false)

        addSubview(titleLabel)
        addSubview(chevronView)
        toolTip = "Switch workspace, create a new one, or rename or delete this one"
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    private func syncTitle() {
        titleLabel.stringValue = title
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    var preferredWidth: CGFloat {
        let chevronW = ceil(chevronView.image?.size.width ?? 11)
        let titleW = ceil(titleLabel.sizeThatFits(NSSize(width: CGFloat.greatestFiniteMagnitude, height: Self.height)).width)
        return Self.inset + titleW + Self.gap + chevronW + Self.inset
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: preferredWidth, height: Self.height)
    }

    override func layout() {
        super.layout()
        let chevronSize = chevronView.image?.size ?? NSSize(width: 11, height: 7)
        let chevronW = ceil(chevronSize.width)
        let chevronH = ceil(chevronSize.height)
        let titleFit = titleLabel.sizeThatFits(NSSize(width: CGFloat.greatestFiniteMagnitude, height: bounds.height))
        let titleH = min(ceil(titleFit.height), bounds.height)
        let available = max(0, bounds.width - Self.inset * 2 - chevronW - Self.gap)
        let titleW = min(ceil(titleFit.width), available)
        titleLabel.frame = NSRect(x: Self.inset, y: floor((bounds.height - titleH) / 2), width: titleW, height: titleH)
        chevronView.frame = NSRect(x: titleLabel.frame.maxX + Self.gap, y: floor((bounds.height - chevronH) / 2) + 0.5, width: chevronW, height: chevronH)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovered || menuOpen else { return }
        NSColor.labelColor.withAlphaComponent(menuOpen ? 0.10 : 0.06).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        showMenu()
    }

    override func keyDown(with event: NSEvent) {
        if event.characters == " " || event.characters == "\r" || event.keyCode == 125 {
            showMenu()
        } else {
            super.keyDown(with: event)
        }
    }

    func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func item(_ title: String, row: WorkspaceMenu.Row) -> ActionMenuItem {
            ActionMenuItem(title) { [weak self] in
                DispatchQueue.main.async { self?.onPick(row) }
            }
        }
        for row in rows {
            switch row {
            case .saved(let name, let ticked):
                let entry = item(name, row: row)
                entry.state = ticked ? .on : .off
                menu.addItem(entry)
            case .divider:
                menu.addItem(.separator())
            case .newWorkspace:
                menu.addItem(item("New Workspace…", row: row))
            case .saveWorkspace(let enabled):
                let entry = item("Save Workspace…", row: row)
                entry.isEnabled = enabled
                menu.addItem(entry)
            case .rename:
                menu.addItem(item("Rename…", row: row))
            case .delete:
                menu.addItem(item("Delete…", row: row))
            }
        }
        return menu
    }

    func showMenu() {
        guard window != nil else { return }
        let menu = buildMenu()
        menuOpen = true
        needsDisplay = true
        presentMenu(menu, NSPoint(x: Self.inset, y: bounds.height + 2), self)
        menuOpen = false
        if let window {
            hovered = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        } else {
            hovered = false
        }
        needsDisplay = true
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .menuButton }
    override func accessibilityLabel() -> String? { "Workspace, \(title)" }
    override func accessibilityHelp() -> String? { toolTip }
    override func accessibilityPerformPress() -> Bool { showMenu(); return true }
    override func accessibilityPerformShowMenu() -> Bool { showMenu(); return true }
}

private struct WorkspaceHeaderMenu: NSViewRepresentable {
    let title: String
    let rows: [WorkspaceMenu.Row]
    let onPick: (WorkspaceMenu.Row) -> Void

    func makeNSView(context: Context) -> WorkspaceHeaderButton {
        WorkspaceHeaderButton()
    }

    func updateNSView(_ button: WorkspaceHeaderButton, context: Context) {
        button.rows = rows
        button.onPick = onPick
        if button.title != title { button.title = title }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WorkspaceHeaderButton, context: Context) -> CGSize? {
        let ideal = nsView.preferredWidth
        let width = proposal.width.map { min(ideal, $0) } ?? ideal
        return CGSize(width: max(0, width), height: WorkspaceHeaderButton.height)
    }
}

private struct RowTint: EnvironmentKey { static let defaultValue = Color.accentColor }
extension EnvironmentValues {
    /// The colour of the pill behind the sidebar's highlighted row: the theme's primary.
    var rowTint: Color { get { self[RowTint.self] } set { self[RowTint.self] = newValue } }
}

/// The folders made with New Folder…, which the sidebar lists while they're empty (`FolderScan`'s `keep`): any
/// other folder without a page stays out. One with a page in it is listed anyway, and one that has gone is
/// forgotten at the next folder made.
enum MadeFolders {
    private static let key = "madeFolders"

    static var all: Set<URL> {
        Set((UserDefaults.hashbrown.stringArray(forKey: key) ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) })
    }

    static func add(_ folder: URL) {
        let there = (UserDefaults.hashbrown.stringArray(forKey: key) ?? []).filter { FileManager.default.fileExists(atPath: $0) }
        UserDefaults.hashbrown.set(Set(there + [FolderScan.real(folder)]).sorted(), forKey: key)
    }
}

/// A view of the sidebar's, for the window the sidebar is in.
private final class InWindow { weak var view: NSView? }

/// Turns off the list's own highlight, so the pill behind the highlighted row (`FolderRow`) is all that marks it.
private struct NoListHighlight: NSViewRepresentable {
    /// The highlighted row, so this is done again at each highlight: the list of a tab that was behind the
    /// others is built after this view, and its first highlighted row was the system's blue (seen on macOS 26.7).
    var row: URL?
    /// Told which view this is, so the list knows the window it's in.
    var here: InWindow
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        here.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        // The list's table is beside this view, not above it: the nearest one, once both are in the window.
        DispatchQueue.main.async {
            var up: NSView? = view
            while let here = up {
                if let table = Self.table(in: here) { return table.selectionHighlightStyle = .none }
                up = here.superview
            }
        }
    }
    private static func table(in view: NSView) -> NSTableView? {
        (view as? NSTableView) ?? view.subviews.lazy.compactMap(table).first
    }
}

/// One pinned file at the top of the sidebar: its name, then its folder quieter after it (losing its start
/// when narrow, as an `@` row does).
private struct PinnedRow: View {
    let url: URL
    let folder: String
    let selected: Bool
    let unpin: () -> Void
    @Environment(\.rowTint) private var tint

    private var symbol: String {
        switch FilePrep.detect(filename: url.lastPathComponent) {
        case .json: "curlybraces"
        case .html: "chevron.left.slash.chevron.right"
        default: "doc.text"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(url.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            if !folder.isEmpty {
                Text(folder)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(folder.isEmpty ? url.lastPathComponent : "\(url.lastPathComponent), \(folder)")
        .help(url.path)
        .listRowBackground(
            Capsule().fill(tint.opacity(selected ? 0.2 : 0))
                .overlay(Capsule().strokeBorder(tint.opacity(selected ? 0.4 : 0)))
                .padding(.horizontal, 10)
        )
        .draggable(url)
        .contextMenu {
            Button("Unpin") { unpin() }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }
}

/// Submenu under New File… in the sidebar's + menu and every folder's menu.
private struct TemplateMenu: View {
    let templates: [Templates.Item]
    let enabled: Bool
    let pick: (URL) -> Void
    let chooseFolder: () -> Void

    var body: some View {
        Menu("New from Template") {
            if !templates.isEmpty {
                ForEach(templates) { item in
                    Button(item.name) { pick(item.url) }
                        .disabled(!enabled)
                }
                Divider()
            }
            Button("Choose Templates Folder…", action: chooseFolder)
        }
    }
}

private struct FolderRow: View {
    let node: FolderNode
    /// The listing this row is from, for its marks.
    @ObservedObject var trees: FolderTrees
    @Binding var opened: Set<URL>
    /// The set holds the closed folders instead of the open ones: while searching, every folder starts open.
    var listsClosed = false
    let open: (URL, Bool) -> Void
    /// Hides a folder inside an added one, for this workspace.
    let hide: (URL) -> Void
    /// New File…, New from Template… and New Folder… in a folder.
    let newFile: (URL) -> Void
    let newFileFromTemplate: (URL, URL) -> Void
    let templates: [Templates.Item]
    let chooseTemplatesFolder: () -> Void
    let newFolder: (URL) -> Void
    let review: (URL) -> Void
    /// Pin / Unpin on a file row.
    let isPinned: (URL) -> Bool
    let togglePin: (URL) -> Void
    /// The pointer is over this folder's row, which then shows its +.
    @State private var pointed = false
    /// Only for the folders added to the sidebar, not the ones inside them.
    var remove: (() -> Void)?
    /// For an added folder: the folders hidden inside it, and what shows them again.
    var hiddenInside: [(url: URL, name: String)] = []
    var show: ([URL]) -> Void = { _ in }
    /// The highlighted row, which gets a pill in the theme's colour.
    var selected: URL?
    @Environment(\.rowTint) private var tint

    /// Git names files by their real path, which a folder reached through a link doesn't share.
    private var path: String { node.url.resolvingSymlinksInPath().path }
    private var change: Character? { trees.status[path] }
    private var unread: Bool { trees.unread.contains(path) }
    private var changedInside: Bool {
        let prefix = path + "/"
        return trees.status.keys.contains { $0.hasPrefix(prefix) }
    }

    /// What marks the highlighted row: a pill in the theme's colour, in place of the list's own highlight.
    private var pill: some View {
        let on = selected == node.url
        return Capsule().fill(tint.opacity(on ? 0.2 : 0))
            .overlay(Capsule().strokeBorder(tint.opacity(on ? 0.4 : 0)))
            .padding(.horizontal, 10)
    }

    var body: some View {
        if let children = node.children {
            DisclosureGroup(isExpanded: Binding(get: { opened.contains(node.url) != listsClosed }, set: { open in
                if open != listsClosed { opened.insert(node.url) } else { opened.remove(node.url) }
            })) {
                ForEach(children) { FolderRow(node: $0, trees: trees, opened: $opened, listsClosed: listsClosed, open: open, hide: hide, newFile: newFile, newFileFromTemplate: newFileFromTemplate, templates: templates, chooseTemplatesFolder: chooseTemplatesFolder, newFolder: newFolder, review: review, isPinned: isPinned, togglePin: togglePin, selected: selected) }
            } label: {
                HStack(spacing: 4) {
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(node.name)
                            // Where an added folder is, under its name (the owner, 2026-12-09): two projects'
                            // `docs` read the same, and one may be on another Mac. Cut in the middle, so the
                            // start (the disk) and the end (the project) both stay.
                            if remove != nil {
                                Text((node.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    } icon: {
                        Image(systemName: "folder")
                    }
                        .accessibilityLabel(node.name)
                    Spacer(minLength: 0)
                    // The + the owner asked for on each folder (2026-12-09): a file in this folder, named and
                    // nothing else. There for the pointer only, so the rows stay quiet; the folder's own menu
                    // has the same.
                    if pointed {
                        Button { newFile(node.url) } label: { Image(systemName: "plus") }
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("New File in \(node.name)")
                            .help("New file in this folder")
                    }
                }
                    .badge(changedInside ? Text("●").foregroundColor(.orange) : nil)
                    // The row's whole height too: the label alone is half of it, and a click above or below the
                    // name did nothing (seen on macOS 26.7).
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onHover { pointed = $0 }
                    // A click anywhere on the row opens or closes the folder, highlighted or not.
                    .onTapGesture { opened.formSymmetricDifference([node.url]) }
                    .help(node.url.path)
                    .contextMenu {
                        Button("New File…") { newFile(node.url) }
                        TemplateMenu(templates: templates, enabled: true,
                                     pick: { newFileFromTemplate(node.url, $0) },
                                     chooseFolder: chooseTemplatesFolder)
                        Button("New Folder…") { newFolder(node.url) }
                        Button("Review This Folder") { review(node.url) }
                        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
                        if let remove {
                            Button("Remove from Sidebar", action: remove)
                            if !hiddenInside.isEmpty { HiddenFoldersMenu(hidden: hiddenInside, show: show) }
                        } else {
                            // Not listed, read or watched from here on, for this workspace: File → Hidden
                            // Folders, or the added folder's own menu, shows it again.
                            Button("Hide Folder") { hide(node.url) }
                        }
                    }
            }
            .tag(SidebarRowID.item(node.url))
            .id(SidebarRowID.item(node.url))
            .listRowBackground(pill)
        } else {
            Label(node.name, systemImage: FilePrep.detect(filename: node.name) == .json ? "curlybraces" : FilePrep.detect(filename: node.name) == .html ? "chevron.left.slash.chevron.right" : "doc.text")
                // Named for VoiceOver, which read the rows with no name (B8.3).
                .accessibilityLabel(node.name)
                // A long name keeps its end, which is where names like report-2 and report-3 differ.
                .truncationMode(.middle)
                .help(node.url.path)
                // A dot for a file changed since it was read here; then Git's letter.
                .badge(unread || change != nil ? (unread ? Text("●").foregroundColor(.accentColor) : Text(""))
                       + (change.map { Text(unread ? " " + String($0) : String($0)).foregroundColor($0 == "M" ? .orange : .green) } ?? Text("")) : nil)
                .accessibilityValue([unread ? "Changed since you last read it" : nil,
                                     change.map { $0 == "M" ? "Changed since the last commit" : "New since the last commit" }].compactMap { $0 }.joined(separator: ", "))
                .tag(SidebarRowID.item(node.url))
                .id(SidebarRowID.item(node.url))
                .listRowBackground(pill)
                // Onto the page, a file becomes a link to it.
                .draggable(node.url)
                .contextMenu {
                    Button("Open in New Tab") { open(node.url, true) }
                    Button(isPinned(node.url) ? "Unpin" : "Pin") { togglePin(node.url) }
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
                    Button("Copy Path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(node.url.path, forType: .string)
                    }
                }
        }
    }
}

/// Save Workspace, a sheet in the window's theme: the name, the folders it saves (and how many hidden ones stay
/// hidden), and where it's listed afterwards. A name another workspace has says so, and Save becomes Replace.
/// Not private: the checks draw it.
struct SaveWorkspaceSheet: View {
    let workspace: Workspace
    let theme: HBTheme
    /// The workspaces saved so far.
    let saved: [Workspace]
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String

    init(workspace: Workspace, theme: HBTheme, saved: [Workspace], onSave: @escaping (String) -> Void) {
        self.workspace = workspace
        self.theme = theme
        self.saved = saved
        self.onSave = onSave
        _name = State(initialValue: Workspace.nameField(for: workspace).stringValue)
    }

    /// The name to save under, without spaces at its ends, and whether it replaces another saved workspace.
    static func outcome(_ typed: String, workspace: Workspace, saved: [Workspace]) -> (name: String, replaces: Bool)? {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        return (name, name != workspace.name && saved.contains { $0.name == name })
    }

    private func color(_ color: NSColor) -> Color { Color(nsColor: color) }

    var body: some View {
        let outcome = Self.outcome(name, workspace: workspace, saved: saved)
        let hidden = workspace.hidden.count
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up").font(.system(size: 22)).foregroundStyle(color(theme.accent))
                    .accessibilityHidden(true)
                Text("Save Workspace").font(.system(size: 17, weight: .bold)).foregroundStyle(color(theme.ink))
                    .accessibilityAddTraits(.isHeader)
            }
            caption("Name")
            WorkspaceNameField(workspace: workspace, theme: theme, text: $name)
                .frame(height: 30)
                .padding(.horizontal, 8)
                .background(RoundedRectangle(cornerRadius: 7).fill(color(theme.paper)))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(color(theme.primary), lineWidth: 2))
            if let outcome, outcome.replaces {
                Text("A saved workspace is called “\(outcome.name)”. Replace gives it this window’s folders.")
                    .font(.system(size: 11.5)).foregroundStyle(color(theme.calloutColor(.caution)))
                    .fixedSize(horizontal: false, vertical: true)
            }
            caption("Folders").padding(.top, 2)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(workspace.folders, id: \.self) { folder in
                        row("folder", (folder.path as NSString).abbreviatingWithTildeInPath, ink: theme.ink, symbol: theme.accent)
                    }
                    if hidden > 0 {
                        row("eye.slash", hidden == 1 ? "1 hidden folder is kept hidden" : "\(hidden) hidden folders are kept hidden",
                            ink: theme.muted, symbol: theme.muted)
                    }
                }
                .padding(.vertical, 4)
            }
            // Six rows, then it scrolls.
            .frame(height: min(CGFloat(workspace.folders.count + (hidden > 0 ? 1 : 0)) * 28 + 8, 176))
            .background(RoundedRectangle(cornerRadius: 8).fill(color(theme.paper)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(color(theme.tableLine)))
            Text("It’s listed in File › Open Workspace and the Dock menu, and every window showing it keeps it up to date.")
                .font(.system(size: 11.5)).foregroundStyle(color(theme.muted))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button { save() } label: {
                    Text(outcome?.replaces == true ? "Replace" : "Save")
                }
                .buttonStyle(FilledButton(theme: theme))
                .keyboardShortcut(.defaultAction)
                .disabled(outcome == nil)
            }
            .controlSize(.large)
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 380)
        .background(color(theme.codeBackground))
        .tint(color(theme.primary))
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
    }

    /// The name as it is when Save is pressed, not as it was when the button was drawn: Return's shortcut kept an
    /// older copy of the action, and saved "S" or "Sa" for "Samples" (seen on m1).
    private func save() {
        guard let outcome = Self.outcome(name, workspace: workspace, saved: saved) else { return }
        onSave(outcome.name)
        dismiss()
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(color(theme.muted)).accessibilityAddTraits(.isHeader)
    }

    private func row(_ symbol: String, _ text: String, ink: NSColor, symbol tint: NSColor) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color(tint)).accessibilityHidden(true)
            Text(text).font(.system(size: 12.5)).foregroundStyle(color(ink)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
    }
}

/// The sheet's name field: AppKit's, named for VoiceOver (`Workspace.nameField`), on the theme's page.
struct WorkspaceNameField: NSViewRepresentable {
    let workspace: Workspace
    let theme: HBTheme
    @Binding var text: String

    func makeNSView(context: Context) -> NSTextField {
        let field = Workspace.nameField(for: workspace)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 14)
        field.delegate = context.coordinator
        // Typing replaces the suggested name, as it did in the alert.
        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.text = $text
        field.textColor = theme.ink
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        func controlTextDidChange(_ note: Notification) {
            if let field = note.object as? NSTextField { text.wrappedValue = field.stringValue }
        }
    }
}
