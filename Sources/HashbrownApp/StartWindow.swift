import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The start page's window: shown when Hashbrown opens with nothing to show, and when its Dock icon is clicked
/// with no window open. It closes when a file opens. ⌘N is still New Document.
@MainActor
enum StartWindow {
    private(set) static var window: NSWindow?
    static let size = NSSize(width: 780, height: 520)

    /// The window, made but not shown (the checks look at it without putting it on screen).
    @discardableResult
    static func make() -> NSWindow {
        if let window { return window }
        let made = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                            backing: .buffered, defer: false)
        made.title = "Welcome to Hashbrown"
        made.titleVisibility = .hidden
        made.titlebarAppearsTransparent = true
        made.isMovableByWindowBackground = true
        made.isReleasedWhenClosed = false
        // Not a tab among the documents, which open as tabs.
        made.tabbingMode = .disallowed
        made.contentView = NSHostingView(rootView: StartPane())
        made.center()
        window = made
        return made
    }

    static func show() {
        make().makeKeyAndOrderFront(nil)
    }

    static func close() {
        guard let window else { return }
        window.close()
        window.contentView = nil
        Self.window = nil
    }
}

/// Folders opened here, newest first, with when: File › Open Recent keeps files only.
enum RecentFolders {
    static let key = "recentFolders"
    static let limit = 6

    static func record(_ folders: [URL]) {
        var dates = UserDefaults.hashbrown.dictionary(forKey: key) as? [String: Double] ?? [:]
        for folder in folders { dates[folder.standardizedFileURL.path] = Date().timeIntervalSince1970 }
        if dates.count > 50 { dates = Dictionary(uniqueKeysWithValues: dates.sorted { $0.value > $1.value }.prefix(50).map { ($0.key, $0.value) }) }
        UserDefaults.hashbrown.set(dates, forKey: key)
    }

    /// The ones still there, newest first.
    static func list(limit: Int = limit) -> [(url: URL, date: Date)] {
        let dates = UserDefaults.hashbrown.dictionary(forKey: key) as? [String: Double] ?? [:]
        return Array(dates.sorted { $0.value > $1.value }.lazy
            .map { (url: URL(fileURLWithPath: $0.key, isDirectory: true), date: Date(timeIntervalSince1970: $0.value)) }
            .filter { (try? $0.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .prefix(limit))
    }
}

/// The start page: on the left New Document, Open File…, Open Folder… and a drop target; on the right recent
/// files with their folder and when they were read, recent folders with their file counts, and workspaces. At
/// the bottom, until it's answered or dismissed, whether .md files should open in Hashbrown.
struct StartPane: View {
    /// Lists to show in place of the real ones (the checks' pictures).
    var recent: [URL]?
    var folders: [(url: URL, date: Date)]?
    var now = Date()
    @ObservedObject private var app = AppState.shared
    @Environment(\.colorScheme) private var systemScheme
    /// The files File › Open Recent has, the ones that are still there. Read again whenever Hashbrown comes to
    /// the front: nothing says when that list changes.
    @State private var listed = StartPane.recent(StartPane.recentFiles())
    @State private var listedFolders = RecentFolders.list()
    @State private var counts: [URL: Int] = [:]
    @State private var asking: Bool
    @State private var dropping = false

    /// `asks` in place of whether to ask about .md files (the checks' pictures).
    init(recent: [URL]? = nil, folders: [(url: URL, date: Date)]? = nil, now: Date = Date(), asks: Bool? = nil) {
        self.recent = recent
        self.folders = folders
        self.now = now
        _asking = State(initialValue: asks ?? StartPane.asksForMarkdown())
    }

    /// Where recent files come from: File › Open Recent's own list. (The checks put theirs here.)
    static var recentFiles: () -> [URL] = { NSDocumentController.shared.recentDocumentURLs }

    /// As many as the page has room for, newest first, without the ones that have gone: moved, deleted, or
    /// on a disk that isn't connected.
    static func recent(_ urls: [URL], limit: Int = 5) -> [URL] {
        Array(urls.lazy.filter { (try? $0.checkResourceIsReachable()) == true }.prefix(limit))
    }

    /// The question the alert asked at the second launch, now a line here: until Hashbrown opens .md files,
    /// or the line is dismissed. The first launch is for reading.
    @MainActor static func asksForMarkdown(launches: Int = UserDefaults.hashbrown.integer(forKey: "HBLaunches"),
                                dismissed: Bool = UserDefaults.hashbrown.bool(forKey: "HBAskedDefault"),
                                opens: Bool? = nil) -> Bool {
        guard launches >= 2, !dismissed else { return false }
        return !(opens ?? AppState.opensMarkdown())
    }

    /// When, in a few words: "4 min ago", "1 h ago", "Yesterday", a weekday this week, else the date.
    static func when(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "Just now" }
        if seconds < 3600 { return "\(Int(seconds / 60)) min ago" }
        if calendar.isDate(date, inSameDayAs: now) { return "\(Int(seconds / 3600)) h ago" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        if seconds < 6 * 86400 { return date.formatted(.dateTime.weekday(.abbreviated)) }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    /// The app .md files open in now, by its name.
    private static var markdownApp: String? {
        guard let type = UTType(filenameExtension: "md"), let app = NSWorkspace.shared.urlForApplication(toOpen: type) else { return nil }
        return FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
    }

    private var dark: Bool {
        switch app.appearance {
        case .dark: true
        case .paper: false
        case .system: systemScheme == .dark
        }
    }

    private var theme: HBTheme { app.theme(dark: dark) }
    private func color(_ color: NSColor) -> Color { Color(nsColor: color) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                left
                right
            }
            if asking { markdownLine }
        }
        // The window's own width, not a least one: asked for its ideal size, the page came out at its columns' own
        // widths, centred on the window's grey (seen on m1). Its height is the window's, title bar included.
        .frame(width: StartWindow.size.width)
        .frame(minHeight: StartWindow.size.height, maxHeight: .infinity)
        .background(color(theme.paper))
        .environment(\.colorScheme, dark ? .dark : .light)
        .tint(color(theme.accent))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in reread() }
        .onAppear { reread() }
    }

    private func reread() {
        let files = StartPane.recent(StartPane.recentFiles())
        if files != listed { listed = files }
        listedFolders = RecentFolders.list()
        // Each folder's Markdown files, as its sidebar last listed them.
        counts = Dictionary(uniqueKeysWithValues: listedFolders.compactMap { folder in SidebarRecord.read(folder.url).map { (folder.url, $0.files.count) } })
    }

    enum Action: String, CaseIterable, Identifiable {
        case newDocument = "New Document"
        case openFile = "Open File…"
        case openFolder = "Open Folder…"
        case newWorkspace = "New Workspace…"

        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .newDocument: "square.and.pencil"
            case .openFile: "doc"
            case .openFolder: "folder.badge.plus"
            case .newWorkspace: "square.stack.3d.up"
            }
        }
        var shortcut: String {
            switch self {
            case .newDocument: "⌘N"
            case .openFile: "⌘O"
            case .openFolder, .newWorkspace: ""
            }
        }
    }

    private func run(_ item: Action) {
        switch item {
        case .newDocument: NSDocumentController.shared.newDocument(nil)
        case .openFile: NSDocumentController.shared.openDocument(nil)
        case .openFolder: openFolders(Workspace.chooseFolders())
        case .newWorkspace: newWorkspace()
        }
    }

    private var left: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                .resizable()
                .frame(width: 72, height: 72)
                .padding(.top, 34)
                .accessibilityHidden(true)
            Text("Hashbrown").font(.system(size: 26, weight: .bold)).foregroundStyle(color(theme.ink)).padding(.top, 6)
                .accessibilityAddTraits(.isHeader)
            Text("Read and edit Markdown").font(.system(size: 13)).foregroundStyle(color(theme.muted))
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Action.allCases) { item in
                    action(item.symbol, item.rawValue, item.shortcut) { run(item) }
                }
            }
            .padding(.top, 22)
            Spacer(minLength: 12)
            VStack(spacing: 6) {
                Image(systemName: "arrow.down.doc").font(.system(size: 20)).foregroundStyle(color(theme.accent))
                Text("Drop a file or folder here").font(.system(size: 12)).foregroundStyle(color(theme.muted))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 92)
            .background(RoundedRectangle(cornerRadius: 10).fill(dropping ? color(theme.primary).opacity(0.16) : .clear))
            .background(RoundedRectangle(cornerRadius: 10).strokeBorder(dropping ? color(theme.primary) : color(theme.tableLine), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
            .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
                for provider in providers {
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        guard let url else { return }
                        DispatchQueue.main.async { AppDelegate.open([url]) }
                    }
                }
                return true
            }
            .accessibilityElement(children: .combine)
        }
        .padding(22)
        .frame(width: 270)
        .frame(maxHeight: .infinity)
        .background(LinearGradient(stops: BarWash.stops(theme).map { .init(color: color($0.color), location: $0.at) }, startPoint: .top, endPoint: .bottom))
    }

    private var right: some View {
        let files = recent ?? listed
        let folderList = folders ?? listedFolders
        let read = ReadRecord.dates()
        return ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                if files.isEmpty && folderList.isEmpty && app.workspaces.isEmpty {
                    Text("Files and folders you open show here.").font(.system(size: 13)).foregroundStyle(color(theme.muted))
                        .padding(.leading, 10).padding(.top, 8)
                }
                if !files.isEmpty {
                    head("Recent Files")
                    ForEach(files, id: \.self) { url in
                        let date = read[url.resolvingSymlinksInPath().path].map { Date(timeIntervalSince1970: $0) }
                        row(FilePrep.detect(filename: url.lastPathComponent) == .json ? "curlybraces" : "doc.text", url.lastPathComponent,
                            place(url.deletingLastPathComponent()), date.map { Self.when($0, now: now) } ?? "") {
                            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
                                if let error { NSApp.presentError(error) }
                            }
                        }
                    }
                }
                if !folderList.isEmpty {
                    head("Folders").padding(.top, 10)
                    ForEach(folderList, id: \.url) { folder in
                        let count = counts[folder.url].map { " · \($0) file\($0 == 1 ? "" : "s")" } ?? ""
                        row("folder", folder.url.lastPathComponent, place(folder.url) + count, Self.when(folder.date, now: now)) {
                            openFolders([folder.url])
                        }
                    }
                }
                if !app.workspaces.isEmpty {
                    head("Workspaces").padding(.top, 10)
                    ForEach(app.workspaces, id: \.name) { saved in
                        row("square.stack.3d.up", saved.name ?? "", saved.folders.map(\.lastPathComponent).joined(separator: ", "), "") {
                            SidebarOpen.openWorkspace(saved)
                            StartWindow.close()
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 20)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var markdownLine: some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle").foregroundStyle(color(theme.accent)).accessibilityHidden(true)
            Text(Self.markdownApp.map { "Markdown files open in \($0). Open them in Hashbrown?" } ?? "Open Markdown files in Hashbrown?")
                .font(.system(size: 12)).foregroundStyle(color(theme.ink))
            Spacer()
            Button("Use Hashbrown") {
                app.makeDefaultForMarkdown()
                UserDefaults.hashbrown.set(true, forKey: "HBAskedDefault")
                asking = false
            }
            .buttonStyle(FilledButton(theme: theme))
            .controlSize(.small)
            Button {
                UserDefaults.hashbrown.set(true, forKey: "HBAskedDefault")
                asking = false
            } label: {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(color(theme.muted))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Don’t Ask Again")
            .help("Don’t ask again. Settings › General can still do it.")
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .background(color(theme.codeBackground))
        .overlay(alignment: .top) { Rectangle().fill(color(theme.tableLine)).frame(height: 1) }
    }

    private func place(_ folder: URL) -> String { (folder.path as NSString).abbreviatingWithTildeInPath }

    /// Folders open in a new window's sidebar, as a folder opened from Finder does.
    private func openFolders(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        var workspace = Workspace()
        workspace.add(urls)
        SidebarOpen.openWorkspace(workspace)
        StartWindow.close()
    }

    private func newWorkspace() {
        guard let workspace = Workspace.createInteractive() else { return }
        SidebarOpen.openWorkspace(workspace)
        StartWindow.close()
    }

    private func action(_ symbol: String, _ name: String, _ key: String, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 20).foregroundStyle(color(theme.accent)).accessibilityHidden(true)
                Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(color(theme.ink))
                Spacer()
                Text(key).font(.system(size: 12)).foregroundStyle(color(theme.muted)).accessibilityHidden(true)
            }
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func head(_ text: String) -> some View {
        Text(text.uppercased()).font(.system(size: 11, weight: .semibold)).foregroundStyle(color(theme.muted)).padding(.leading, 10)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ symbol: String, _ name: String, _ place: String, _ when: String, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 18).foregroundStyle(color(theme.accent)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).font(.system(size: 13, weight: .medium)).foregroundStyle(color(theme.ink)).lineLimit(1).truncationMode(.middle)
                    Text(place).font(.system(size: 11)).foregroundStyle(color(theme.muted)).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Text(when).font(.system(size: 11).monospacedDigit()).foregroundStyle(color(theme.muted))
            }
            .padding(.horizontal, 10)
            .frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(StartRowStyle(theme: theme))
        .help(place)
        .accessibilityLabel([name, place, when].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

/// A row lit with the theme's primary under the pointer, as the mockup's first row.
private struct StartRowStyle: ButtonStyle {
    let theme: HBTheme

    func makeBody(configuration: Configuration) -> some View {
        Lit(configuration: configuration, theme: theme)
    }

    private struct Lit: View {
        let configuration: ButtonStyleConfiguration
        let theme: HBTheme
        @State private var over = false

        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: theme.primary).opacity(configuration.isPressed ? 0.3 : over ? 0.16 : 0)))
                .onHover { over = $0 }
        }
    }
}
