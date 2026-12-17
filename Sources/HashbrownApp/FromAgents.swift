import AppKit
import SwiftUI

/// The files agents open with `hashbrown open`: one window, From agents, whose sidebar lists them by who sent
/// them, newest first, each with a dot until it's marked read. A file in a temporary folder is copied into the
/// default folder as it arrives and whenever it's read again, and shown from there once it's gone. The record
/// is in the app's settings (`agentFiles`), the newest `AgentFiles.limit`.
@MainActor
final class FromAgents: ObservableObject {
    static let shared = FromAgents()
    static let key = "agentFiles"
    /// The window's tabbing identifier: no file opened another way becomes one of its tabs.
    static let tabbing = "hashbrown.agents"

    @Published private(set) var records: [AgentRecord] = []
    /// Each file's modification date when last looked at, by its record's path: its copy's once it's gone.
    @Published private(set) var stamps: [String: Double] = [:]
    /// The records by every path a window may have them under: the file's, its copy's, and their real paths.
    private var byPath: [String: AgentRecord] = [:]
    private var refreshing = false
    private var again = false

    private init() {
        records = UserDefaults.hashbrown.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([AgentRecord].self, from: $0) } ?? []
        index()
        // A file shown or read again from disk: its copy follows it, and its dot is judged again.
        NotificationCenter.default.addObserver(forName: ReadRecord.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    private func save() {
        UserDefaults.hashbrown.set(try? JSONEncoder().encode(records), forKey: Self.key)
        index()
        refresh()
    }

    private func index() {
        var paths: [String: AgentRecord] = [:]
        for record in records.reversed() {
            for path in [record.path, record.copy].compactMap({ $0 }) {
                paths[path] = record
                paths[URL(fileURLWithPath: path).resolvingSymlinksInPath().path] = record
            }
        }
        byPath = paths
    }

    /// The record of the file a tab shows, if an agent sent it: by the file's path or its copy's. Asked for every
    /// tab after every event (`WindowTabs.read`), so it never asks the disk: the index has the real paths too.
    func record(for url: URL?) -> AgentRecord? {
        guard let url, !byPath.isEmpty else { return nil }
        return byPath[url.path] ?? byPath[url.standardizedFileURL.path]
    }

    func isUnread(_ record: AgentRecord) -> Bool { !AgentFiles.isRead(record, stamp: stamps[record.path]) }

    /// What the window shows for a record: the file, or its copy once the file is gone.
    func shown(_ record: AgentRecord) -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: record.path) { return URL(fileURLWithPath: record.path) }
        return record.copy.flatMap { fm.fileExists(atPath: $0) ? URL(fileURLWithPath: $0) : nil }
    }

    nonisolated static func stamp(_ path: String) -> Double? {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970
    }

    /// Copies a file to its copy's place with its own date, which the read mark is judged by, and where it came
    /// from in the copy's metadata (`AgentFiles.writeCopy`).
    @discardableResult
    nonisolated static func copy(_ path: String, to copy: String, sender: String) -> Bool {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let date = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return false }
        return (try? AgentFiles.writeCopy(data, to: URL(fileURLWithPath: copy), original: path, sender: sender, date: date)) != nil
    }

    /// Reads each file's date, and copies a temporary file again when it changed since its copy was made.
    func refresh() {
        guard !refreshing else { again = true; return }
        refreshing = true
        let records = records
        Task { [weak self] in
            let stamps = await Task.detached(priority: .utility) { () -> [String: Double] in
                var stamps: [String: Double] = [:]
                for record in records {
                    let own = Self.stamp(record.path)
                    if let own, let copy = record.copy, Self.stamp(copy).map({ abs($0 - own) >= 0.001 }) ?? true {
                        Self.copy(record.path, to: copy, sender: record.sender.name)
                    }
                    stamps[record.path] = own ?? record.copy.flatMap(Self.stamp)
                }
                return stamps
            }.value
            guard let self else { return }
            self.refreshing = false
            if self.again {
                self.again = false
                return self.refresh()
            }
            if stamps != self.stamps { self.stamps = stamps }
        }
    }

    /// `hashbrown open` from an agent: on record, copied if it's temporary, and shown in the From agents window.
    /// `pane` is the Rex pane it came from, if the link names one.
    func arrived(_ url: URL, from sender: AgentSender, pane: String? = nil, anchor: Anchor? = nil) {
        var record = AgentRecord(path: url.path, sender: sender, opened: Date().timeIntervalSince1970, pane: pane)
        if AgentFiles.isTemporary(url.path) || AgentFiles.isTemporary(url.resolvingSymlinksInPath().path) {
            // Its copy's place is kept from its first arrival; a new one takes a name no other file has there.
            let claimed = Set(records.compactMap { $0.path == url.path ? nil : $0.copy })
            let copy = records.first { $0.path == url.path }?.copy ?? AgentFiles.copyURL(for: url.path, sender: sender, in: AppState.shared.defaultFolder) {
                claimed.contains($0.path) || FileManager.default.fileExists(atPath: $0.path)
            }.path
            if Self.copy(url.path, to: copy, sender: sender.name) { record.copy = copy }
        }
        records = AgentFiles.adding(record, to: records)
        if let data = try? Data(contentsOf: url) {
            records[0] = AgentFiles.seen(records[0], stamp: Self.stamp(url.path), text: FilePrep.decode(data))
        }
        save()
        open(url, anchor: anchor)
    }

    /// A page read its file from disk (opened, or reloaded after another program wrote it): unless the file has
    /// the date Hashbrown's own last save left, the agent wrote what it holds, which "edited" is judged against.
    func seen(_ url: URL, text: String) {
        guard let path = record(for: url)?.path, let index = records.firstIndex(where: { $0.path == path }) else { return }
        let next = AgentFiles.seen(records[index], stamp: Self.stamp(url.path), text: text)
        guard next != records[index] else { return }
        records[index] = next
        save()
    }

    /// Hashbrown saved the file (any save, autosave too: `NSDocument.recordsAgentSaves`): its date now is its own.
    func savedHere(_ url: URL) {
        guard let path = record(for: url)?.path, let index = records.firstIndex(where: { $0.path == path }),
              let stamp = Self.stamp(url.path), records[index].saved != stamp else { return }
        records[index].saved = stamp
        save()
    }

    /// Whether Window › From Agents has a file to show: one of the list's is still on disk, or its copy.
    var hasFiles: Bool { records.contains { stamps[$0.path] != nil } }

    /// Window › From Agents: the window brought forward when it's open; else made with the files not read yet as
    /// its tabs, or, every file read, with the newest one still there, so the list is never out of reach.
    @discardableResult
    func showWindow() -> Bool {
        if let window = WindowTabs.agentsWindow {
            (window.tabGroup?.selectedWindow ?? window).makeKeyAndOrderFront(nil)
            NSApp.activate()
            return true
        }
        if openUnread() > 0 { return true }
        guard let newest = records.lazy.compactMap(shown).first else { return false }
        open(newest)
        return true
    }

    /// The window just made, until its page has appeared and it's found by its sidebar (`WindowTabs.agentsWindow`).
    private weak var made: NSWindow?
    /// Files that came while the window was being made: they go in it once it's there.
    private var waiting: [URL]?

    /// Shows a file in the From agents window: a tab at the end of it, or the window made for it. A file open
    /// anywhere comes forward where it is.
    func open(_ url: URL, anchor: Anchor? = nil) {
        if let anchor { Anchors.pending[url.standardizedFileURL] = anchor }
        let sidebar = WindowTabs.Sidebar(shown: true, agents: true)
        let window = WindowTabs.agentsWindow ?? made.flatMap { NSDocumentController.shared.document(for: $0) != nil ? $0 : nil }
        if let window {
            // A tab joining the window takes its sidebar as it is (`WindowTabs.join`).
            SidebarOpen.open(url, from: window.tabGroup?.windows.last ?? window, newTab: true, sidebar: sidebar)
        } else if waiting != nil {
            if waiting?.contains(url) == false { waiting?.append(url) }
        } else {
            waiting = []
            SidebarOpen.openWindow(url, sidebar: sidebar) { [weak self] window in
                guard let self else { return }
                self.made = window
                let next = self.waiting ?? []
                self.waiting = nil
                for file in next where file != url { self.open(file) }
            }
        }
        NotificationCenter.default.post(name: Anchors.arrived, object: nil)
    }

    /// At launch: the files not read yet, as the tabs of one window, the oldest first.
    @discardableResult
    func openUnread() -> Int {
        let unread = records.filter { isUnreadNow($0) }.compactMap(shown).reversed()
        for url in unread { open(url) }
        return unread.count
    }

    /// The read rule with the file's date read now, for launch, before the first refresh is in.
    private func isUnreadNow(_ record: AgentRecord) -> Bool {
        !AgentFiles.isRead(record, stamp: Self.stamp(record.path) ?? record.copy.flatMap(Self.stamp))
    }

    /// Marks a file read at the date it has now, as Folder Review does: only when the page shows what's on disk.
    /// Its tab closes; it stays in the list. Returns what went wrong, if anything.
    func markRead(_ url: URL, text: String?) -> String? {
        guard let record = record(for: url), let shown = shown(record), let stamp = Self.stamp(shown.path) else {
            return "This file isn’t on disk any more."
        }
        if let text {
            guard let bytes = try? Data(contentsOf: shown), FilePrep.decode(bytes).utf8.elementsEqual(text.utf8) else {
                return "This page differs from the file on disk. Save or reload it before marking it read."
            }
        }
        set(record, read: stamp)
        for document in NSDocumentController.shared.documents where document.fileURL.map({ self.record(for: $0)?.path == record.path }) == true {
            for controller in document.windowControllers where WindowTabs.isAgents(controller.window) { controller.window?.performClose(nil) }
        }
        return nil
    }

    func markUnread(_ record: AgentRecord) { set(record, read: nil) }

    /// Mark Read on a file gone with no copy, which has no date and no page: it keeps the mark while it's gone.
    func markGoneRead(_ record: AgentRecord) { set(record, read: record.opened) }

    /// Rename Tab on an agent's file: the name Hashbrown shows; the file, the agent's, keeps its own.
    func rename(_ record: AgentRecord, to typed: String) {
        guard let index = records.firstIndex(where: { $0.path == record.path }) else { return }
        records[index].name = AgentFiles.shownName(typed: typed, for: record.path)
        save()
    }

    func remove(_ record: AgentRecord) {
        records.removeAll { $0.path == record.path }
        save()
    }

    private func set(_ record: AgentRecord, read: Double?) {
        guard let index = records.firstIndex(where: { $0.path == record.path }) else { return }
        records[index].read = read
        save()
    }

    /// For the checks: forget every record.
    func reset() {
        records = []
        stamps = [:]
        save()
    }
}

/// An agent's mark: the one-colour icon LobeHub Icons draws for its maker (Resources/AgentIcons, MIT), in the
/// ink around it. A family without one has none.
enum AgentIcon {
    /// Where the icons are: the app's resources, or the checks' copy of the repository's.
    static var folder: URL? = Bundle.main.resourceURL?.appendingPathComponent("AgentIcons", isDirectory: true)
    private static var cache: [AgentFamily: NSImage] = [:]

    static func file(_ family: AgentFamily) -> String? {
        switch family {
        case .claude: "claudecode"
        case .codex: "openai"
        case .grok: "grok"
        case .gemini: "gemini"
        case .opencode, .other: nil
        }
    }

    static func image(_ family: AgentFamily, size: CGFloat = 13) -> NSImage? {
        if let made = cache[family] { return made }
        guard let name = file(family), let url = folder?.appendingPathComponent(name + ".svg"), let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: size, height: size)
        image.isTemplate = true
        cache[family] = image
        return image
    }
}

/// A tab's icon: the agent's mark for a file an agent sent, the page's otherwise; and the model as a small tag.
struct TabIcon: View {
    let sender: AgentSender?
    var width: CGFloat? = nil

    var body: some View {
        if let sender {
            Group {
                if let image = AgentIcon.image(sender.family) {
                    Image(nsImage: image).renderingMode(.template)
                } else {
                    Image(systemName: "terminal").font(.system(size: 12))
                }
            }
            .frame(width: width)
            .accessibilityLabel("From \(sender.name)")
        } else {
            Image(systemName: "doc.text").font(.system(size: 13)).frame(width: width)
        }
    }
}

struct ModelTag: View {
    let model: String?

    var body: some View {
        if let model {
            Text(model)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .overlay(Capsule().strokeBorder(.secondary.opacity(0.5), lineWidth: 0.5))
                .foregroundStyle(.secondary)
                .accessibilityLabel("Model \(model)")
        }
    }
}

/// The From agents window's sidebar: the files by who sent them, newest first, a dot on each not read yet.
struct AgentFilesList: View {
    @ObservedObject private var agents = FromAgents.shared
    let page: PageController
    let current: URL?
    @Environment(\.rowTint) private var tint
    @State private var here = ListWindow()

    var body: some View {
        let groups = AgentFiles.groups(agents.records)
        VStack(alignment: .leading, spacing: 0) {
            Text("From agents")
                .font(.headline)
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
            if groups.isEmpty {
                ContentUnavailableView("No Files from Agents", systemImage: "tray",
                                       description: Text("A file an agent opens with `hashbrown open` comes here."))
            } else {
                List {
                    ForEach(groups, id: \.sender.name) { group in
                        Section {
                            ForEach(group.files, id: \.path) { row($0) }
                        } header: {
                            HStack(spacing: 6) {
                                TabIcon(sender: group.sender)
                                Text(group.sender.name).lineLimit(1).truncationMode(.middle)
                                ModelTag(model: group.sender.model)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .listStyle(.sidebar)
            }
        }
        .background(ListWindowMark(here: here))
    }

    private func row(_ record: AgentRecord) -> some View {
        let unread = agents.isUnread(record)
        let shown = agents.shown(record)
        let selected = current.map { agents.record(for: $0)?.path == record.path } ?? false
        let name = record.shownName
        return HStack(spacing: 6) {
            Circle().fill(unread ? tint : .clear).frame(width: 7, height: 7)
            Text(name).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(shown == nil ? .secondary : .primary)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { open(record) }
        .listRowBackground(Capsule().fill(tint.opacity(selected ? 0.2 : 0))
            .overlay(Capsule().strokeBorder(tint.opacity(selected ? 0.4 : 0))).padding(.horizontal, 10))
        .help(shown == nil ? "\(record.path) is gone, and there's no copy" : record.copy != nil && shown?.path == record.copy ? "\(record.path) is gone; this is its copy" : record.path)
        .accessibilityLabel(name)
        .accessibilityValue(unread ? "Not read" : "Read")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open(record) }
        .contextMenu {
            if unread {
                Button("Mark Read") {
                    if let shown { _ = agents.markRead(shown, text: nil) } else { agents.markGoneRead(record) }
                }
            } else {
                Button("Mark Unread") { agents.markUnread(record) }
            }
            Button("Reveal in Finder") { if let shown { NSWorkspace.shared.activateFileViewerSelecting([shown]) } }.disabled(shown == nil)
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(shown?.path ?? record.path, forType: .string)
            }
            Divider()
            Button("Remove from List") { agents.remove(record) }
        }
    }

    /// As a folder's file is picked: in a tab after this one, or in this one when it's a blank Untitled page.
    /// In this list's own window: an HTML page shown as a page has no text view to ask.
    private func open(_ record: AgentRecord) {
        guard let url = agents.shown(record) else { return NSSound.beep() }
        if let current, agents.record(for: current)?.path == record.path { return }
        SidebarOpen.open(url, from: here.view?.window ?? page.textView?.window, newTab: current != nil || page.hasText)
    }
}

/// A view of the list's, for the window the list is in.
private final class ListWindow { weak var view: NSView? }

private struct ListWindowMark: NSViewRepresentable {
    let here: ListWindow
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        here.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// Over a page of the From agents window: who sent it, Send to Agent (when it came from a Rex pane and Rex is
/// here), and Mark Read, which closes its tab.
struct AgentStrip: View {
    @ObservedObject private var agents = FromAgents.shared
    @ObservedObject var page: PageController
    let current: URL?
    @State private var message: String?
    @State private var sending = false

    var body: some View {
        if let current, let record = agents.record(for: current) {
            let unread = agents.isUnread(record)
            HStack(spacing: 8) {
                TabIcon(sender: record.sender)
                Text("From \(record.sender.name)").lineLimit(1).truncationMode(.middle)
                ModelTag(model: record.sender.model)
                if current.path == record.copy {
                    Text("Copy: the file is gone").foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if FromAgents.canSend(record) {
                    Button { sending = true } label: {
                        Label("Send to Agent…", systemImage: "paperplane")
                    }
                    .help("Tell \(record.sender.name), in its Rex pane, about your comments and edits")
                    .popover(isPresented: $sending, arrowEdge: .bottom) {
                        SendToAgent(record: record, page: page)
                    }
                }
                if unread {
                    Button {
                        message = agents.markRead(current, text: page.sourceText)
                    } label: {
                        Label("Mark Read", systemImage: "checkmark.circle")
                    }
                    .keyboardShortcut(.return, modifiers: [.command, .control])
                    .help("Mark this file read and close its tab; it stays in the list (⌃⌘Return)")
                } else {
                    Label("Read", systemImage: "checkmark.circle.fill").foregroundStyle(Color(nsColor: page.theme.accent))
                    Button("Mark Unread") { agents.markUnread(record) }
                }
            }
            .alert("Couldn’t mark this file", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(message ?? "") }
            .buttonStyle(.plain)
            .font(.callout)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 38)
            .background { Color(nsColor: page.theme.accent).opacity(0.09) }
        }
    }
}

/// The `rex` command, for Send to Agent. An app has no shell's PATH, so it's looked for where Rex puts it, never
/// where a link says: a `hashbrown://` link can come from any page. Each run has a time limit, never starts a Rex
/// server, and gets only HOME, which is all `rex` needs to find the running server's socket.
enum Rex {
    /// Where Rex puts `rex`: the server it keeps up to date, then the app's own copy, then a package manager's.
    static let places = [
        NSHomeDirectory() + "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex",
        "/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex",
        "/opt/homebrew/bin/rex",
        "/usr/local/bin/rex",
    ]
    /// The `rex` found at launch, if any: without one there's no Send to Agent. The checks put a stand-in here.
    nonisolated(unsafe) static var path: String? = places.first { FileManager.default.isExecutableFile(atPath: $0) }
    /// Runs `rex`; nil when it couldn't run or didn't finish within its time. The checks put a stand-in here.
    nonisolated(unsafe) static var run: ([String]) async -> (status: Int32, out: Data)? = { await execute($0) }

    static func execute(_ arguments: [String], timeout: TimeInterval = 3) async -> (status: Int32, out: Data)? {
        guard let path else { return nil }
        return await withCheckedContinuation { done in
            // A thread of its own: it waits, and waiting on the shared queues can wait for ever (see GitTool).
            Thread {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = ["--autostart=false"] + arguments
                process.environment = ["HOME": NSHomeDirectory()]
                let out = Pipe()
                process.standardOutput = out
                process.standardError = FileHandle.nullDevice
                process.standardInput = FileHandle.nullDevice
                guard (try? process.run()) != nil else { return done.resume(returning: nil) }
                let read = DispatchSemaphore(value: 0)
                let box = RexOutput()
                Thread {
                    box.data = out.fileHandleForReading.readDataToEndOfFile()
                    read.signal()
                }.start()
                guard read.wait(timeout: .now() + timeout) == .success else {
                    process.terminate()
                    return done.resume(returning: nil)
                }
                process.waitUntilExit()
                done.resume(returning: (process.terminationStatus, box.data))
            }.start()
        }
    }

    /// A block method's reply in a pane (`rex block call`).
    static func call(_ pane: String, _ method: String, _ arguments: String? = nil) async -> (status: Int32, out: Data)? {
        await run(["block", "call", "-s", pane, "-b", pane, method] + (arguments.map { [$0] } ?? []))
    }

    /// The pane's label as Rex has it now: where Send to Agent types, shown before it does.
    static func label(_ pane: String) async -> String? {
        guard let reply = await run(["block", "ls", "-s", pane, "--json"]), reply.status == 0,
              let listing = (try? JSONSerialization.jsonObject(with: reply.out)) as? [String: Any],
              let blocks = listing["blocks"] as? [[String: Any]] else { return nil }
        return blocks.first { $0["block_id"] as? String == pane }?["label"] as? String
    }
}

private final class RexOutput: @unchecked Sendable { var data = Data() }

extension FromAgents {
    /// What Send to Agent did: sent, or why it didn't type.
    enum Sent: Equatable {
        case sent
        case refused(String)
    }

    /// Whether a file's strip offers Send to Agent: `rex` is on this Mac and the file came from a Rex pane.
    static func canSend(_ record: AgentRecord) -> Bool { Rex.path != nil && record.pane != nil }

    /// The line for a file as its text stands: the agent's name for it, the file it can read (the copy once the
    /// original is gone), its open comments, whether it was edited, and the person's own words.
    func line(for record: AgentRecord, text: String, note: String) -> String? {
        let current = records.first { $0.path == record.path } ?? record
        let path = shown(current)?.path ?? current.path
        return AgentFiles.sendLine(name: URL(fileURLWithPath: current.path).lastPathComponent, path: path,
                                   comments: AgentFiles.openComments(text), edited: AgentFiles.edited(current, text: text), note: note)
    }

    /// Send to Agent: saves the page, makes the line from the file as saved, asks Rex whether the pane is still
    /// there with an agent in it, not waiting on a question and with nothing typed in its input, and only then
    /// submits the line there (`rex send --submit`: one paste and Enter). Returns the line, to copy when it wasn't sent.
    func send(_ record: AgentRecord, document: NSDocument?, note: String) async -> (line: String?, sent: Sent) {
        if let document, document.isDocumentEdited, let url = document.fileURL, let type = document.fileType {
            let error: Error? = await withCheckedContinuation { done in
                document.save(to: url, ofType: type, for: .saveOperation) { done.resume(returning: $0) }
            }
            if let error { return (nil, .refused("The file couldn’t be saved: \(error.localizedDescription)")) }
        }
        guard let shown = shown(record), let data = try? Data(contentsOf: shown) else {
            return (nil, .refused("This file isn’t on disk any more."))
        }
        guard let line = line(for: record, text: FilePrep.decode(data), note: note) else {
            return (nil, .refused("There’s nothing to send: no comments, no edits, and no words of your own."))
        }
        guard let pane = record.pane, Rex.path != nil else { return (line, .refused("Rex isn’t on this Mac.")) }
        guard let status = await Rex.call(pane, "program_status") else { return (line, .refused("Rex didn’t answer.")) }
        // Rex's own exit for a block it can't find.
        if status.status == 3 { return (line, .refused("The agent’s pane is gone.")) }
        guard status.status == 0, let process = await Rex.call(pane, "process"), process.status == 0 else {
            return (line, .refused("Rex couldn’t reach the agent’s pane."))
        }
        guard let agent = AgentPane.agent(status: status.out, process: process.out) else {
            return (line, .refused("No agent runs in that pane now."))
        }
        if agent.blocked { return (line, .refused("The agent is waiting on an answer in its pane. Answer it there first.")) }
        guard let upTo = await Rex.call(pane, "format", #"{"area":{"from":{"tag":"active","x":0,"y":0},"to":"cursor"}}"#),
              let screen = await Rex.call(pane, "format", #"{"area":{"from":{"tag":"active","x":0,"y":0}},"format":"vt"}"#),
              let cursor = Self.content(upTo), let rows = Self.content(screen) else {
            return (line, .refused("Rex couldn’t read the agent’s screen."))
        }
        switch AgentPane.inputIsEmpty(upToCursor: cursor, screen: rows) {
        case nil: return (line, .refused("Hashbrown couldn’t find the agent’s input box, so it typed nothing."))
        case false?: return (line, .refused("There’s text waiting in the agent’s input. Send or clear it there, then try again."))
        case true?: break
        }
        guard let sent = await Rex.run(["send", "--submit", "-s", pane, "-b", pane, "--", line]), sent.status == 0 else {
            return (line, .refused("Rex couldn’t send the line."))
        }
        return (line, .sent)
    }

    private static func content(_ reply: (status: Int32, out: Data)) -> String? {
        guard reply.status == 0 else { return nil }
        return ((try? JSONSerialization.jsonObject(with: reply.out)) as? [String: Any])?["content"] as? String
    }
}

extension NSDocument {
    /// Swaps in a save that tells From agents when Hashbrown wrote an agent's file (save, Save As, autosave in
    /// place), so the file's next read knows the date is Hashbrown's own and not the agent's.
    static let recordsAgentSaves: Void = {
        guard let own = class_getInstanceMethod(NSDocument.self, #selector(NSDocument.save(to:ofType:for:completionHandler:))),
              let ours = class_getInstanceMethod(NSDocument.self, #selector(NSDocument.hashbrownSave(to:ofType:for:completionHandler:))) else { return }
        method_exchangeImplementations(own, ours)
    }()

    /// In place of `save(to:ofType:for:completionHandler:)` once swapped: this calls AppKit's own.
    @objc private func hashbrownSave(to url: URL, ofType typeName: String, for operation: NSDocument.SaveOperationType,
                                     completionHandler: @escaping (Error?) -> Void) {
        hashbrownSave(to: url, ofType: typeName, for: operation) { error in
            if error == nil, operation != .autosaveElsewhereOperation {
                if Thread.isMainThread {
                    MainActor.assumeIsolated { FromAgents.shared.savedHere(url) }
                } else {
                    DispatchQueue.main.async { MainActor.assumeIsolated { FromAgents.shared.savedHere(url) } }
                }
            }
            completionHandler(error)
        }
    }
}

/// Send to Agent's popover: where the line goes, a line of the person's own, the line as it will be sent, and
/// what happened. Nothing is typed in the pane unless an agent runs there with an empty input.
struct SendToAgent: View {
    let record: AgentRecord
    @ObservedObject var page: PageController
    @Environment(\.dismiss) private var dismiss
    @State private var note = ""
    @State private var label: String?
    @State private var busy = false
    @State private var result: (line: String?, sent: FromAgents.Sent)?

    var body: some View {
        let line = FromAgents.shared.line(for: record, text: page.rawText, note: note)
        VStack(alignment: .leading, spacing: 10) {
            Text("Send to Agent").font(.headline)
            Text("To \(label ?? record.sender.name), in its Rex pane").foregroundStyle(.secondary)
            TextField("A line of your own (optional)", text: $note)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if line != nil, !busy, result?.sent != .sent { send() } }
            Text(line ?? "Nothing to send yet: no comments, no edits, no words of your own.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let result {
                switch result.sent {
                case .sent:
                    Label("Sent.", systemImage: "checkmark.circle").foregroundStyle(.green)
                case .refused(let why):
                    Label(why, systemImage: "exclamationmark.triangle").fixedSize(horizontal: false, vertical: true)
                    if let refused = result.line {
                        Button("Copy Line") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(refused, forType: .string)
                        }
                    }
                }
            }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                if result?.sent == .sent {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Send") { send() }.keyboardShortcut(.defaultAction).disabled(line == nil || busy)
                }
            }
        }
        .padding(16)
        .frame(width: 420)
        .task { if let pane = record.pane { label = await Rex.label(pane) } }
    }

    private func send() {
        busy = true
        result = nil
        let document = page.windowDocument
        Task {
            result = await FromAgents.shared.send(record, document: document, note: note)
            busy = false
        }
    }
}
