import AppKit
import SwiftUI

/// The tabs of one window's group, read from macOS's own tab group. The windows stay real tabs, so ⌃Tab, the
/// Window menu and Merge All Windows work as they did; Hashbrown draws the row itself (`TabStrip`) and hides
/// the system's bar, whose look an app can't change.
@MainActor
final class WindowTabs: ObservableObject {
    struct Tab: Equatable, Identifiable {
        /// The tab's window number.
        let id: Int
        var title: String
        var selected: Bool
        /// The page has edits that aren't saved.
        var edited = false
        /// Who sent the file, when an agent did (`FromAgents`): the tab has its icon and model in place of a page's.
        var sender: AgentSender? = nil
    }

    /// A window on its own is one tab: its name is nowhere else in the bar.
    @Published private(set) var tabs: [Tab] = []
    private(set) weak var window: NSWindow?
    private var watch: NSObjectProtocol?
    private var closing: NSObjectProtocol?
    private var tabWatch: NSKeyValueObservation?
    private weak var lastGroup: NSWindowTabGroup?
    private var lastPeers: [ClosedTabs.WeakWindow] = []
    fileprivate private(set) var closed = false
    /// This tab's file URL, for recording it when the tab closes.
    var fileURL: (() -> URL?)?
    /// Replaces this window's workspace in place (told to the window's other tabs through `sidebar`).
    var switchWorkspace: ((Workspace) -> Void)?
    /// Opens this window's Save Workspace sheet, then switches to the workspace given once it's saved.
    var saveWorkspaceThenSwitch: ((Workspace?) -> Void)?

    func attach(_ window: NSWindow?) {
        self.window = window
        closed = false
        tabWatch = nil
        lastGroup = window?.tabGroup
        lastPeers = []
        if let window {
            Self.models.setObject(self, forKey: window)
            if born == 0 { Self.made += 1; born = Self.made }
            // Track sibling tabs as soon as the window joins a tab group, because AppKit detaches a closing
            // tab from its tab group before posting `NSWindow.willCloseNotification`.
            tabWatch = window.observe(\.tabbedWindows, options: [.initial, .new]) { [weak self] win, _ in
                MainActor.assumeIsolated {
                    guard let self, !self.closed else { return }
                    let others = (win.tabGroup?.windows ?? win.tabbedWindows ?? []).filter { $0 !== win }
                    if !others.isEmpty {
                        self.lastGroup = win.tabGroup
                        self.lastPeers = others.map(ClosedTabs.WeakWindow.init)
                    }
                }
            }
            // A closed tab lets go of its page: `sidebar` holds the page's view, whose state holds this, so a
            // closed tab's page stayed in memory for as long as the app ran.
            if let closing { NotificationCenter.default.removeObserver(closing) }
            closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.closed = true
                    self.tabWatch = nil
                    let closingWindow = note.object as? NSWindow
                    let url = closingWindow.flatMap { NSDocumentController.shared.document(for: $0)?.fileURL }
                        ?? self.fileURL?()
                        ?? closingWindow?.representedURL.flatMap { $0.isFileURL ? $0 : nil }
                    if let url {
                        let liveGroup = closingWindow?.tabGroup
                        let livePeers = (liveGroup?.windows ?? []).filter { $0 !== closingWindow }
                        let group = livePeers.isEmpty ? self.lastGroup : liveGroup
                        let peers = livePeers.isEmpty ? self.lastPeers.compactMap(\.window).filter { $0 !== closingWindow } : livePeers
                        ClosedTabs.shared.record(url, group: group, peers: peers)
                    }
                    self.lastGroup = nil
                    self.lastPeers = []
                    self.sidebar = nil
                    self.fileURL = nil
                    self.switchWorkspace = nil
                    self.saveWorkspaceThenSwitch = nil
                }
            }
        }
        // After every event: a tab opened, closed, renamed or picked from the Window menu posts nothing of its own.
        if watch == nil {
            watch = NotificationCenter.default.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.read() }
            }
        }
        read()
    }

    deinit { [watch, closing].compactMap { $0 }.forEach(NotificationCenter.default.removeObserver) }

    /// The tabs' capsule (`TabsWindow`).
    fileprivate weak var row: NSView?

    /// The row's hook in its scroll view (`TabsScroll`).
    fileprivate weak var scroller: TabsScrollHook?
    private static let scrolls = NSMapTable<NSWindowTabGroup, NSNumber>.weakToStrongObjects()
    /// How far the row of tabs is scrolled: the same in every tab of the window, though each tab is a window
    /// with a row of its own. (A row at another place in each would move the tabs under the pointer at a click.)
    fileprivate var scroll: CGFloat {
        get { (window?.tabGroup).flatMap { Self.scrolls.object(forKey: $0) }.map { CGFloat($0.doubleValue) } ?? 0 }
        set {
            guard let group = window?.tabGroup, newValue != scroll else { return }
            Self.scrolls.setObject(NSNumber(value: Double(newValue)), forKey: group)
            for tab in group.windows { Self.models.object(forKey: tab)?.scroller?.apply() }
        }
    }
    /// This tab is the one showing: only its row says where the row is scrolled to, since a tab behind may
    /// not have been laid out since the window last changed.
    fileprivate var inFront: Bool { window.map { ($0.tabGroup?.selectedWindow ?? $0) === $0 } ?? false }

    /// With the pointer over the tabs the window can't be moved: a drag in the window's top strip moves the
    /// window, and the tab under it too, and the system settles that before the button goes down (seen on
    /// macOS 26.7: turned off at the press, the window still moved).
    private func keepStill() {
        guard let window else { return }
        // With no row in the bar (the tabs are in the sidebar) the window moves as any other.
        let over = row.map { $0.window === window && $0.bounds.contains($0.convert(window.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
        if window.isMovable == over { window.isMovable = !over }
    }

    /// The window fills the screen: it has no buttons of its own for the top bar to leave room for.
    @Published private(set) var fullScreen = false

    func read() {
        guard let window else { return }
        keepStill()
        // Full screen puts the system's toolbar, which is empty, in a window of its own over the top bar
        // (seen on macOS 26.7: a blank band where the tabs were), so there it's hidden.
        // By the open tab: the tabs of a window share the toolbar's being shown, and only the open one is
        // marked full screen (a tab behind it turned the toolbar back on).
        let full = (window.tabGroup?.selectedWindow ?? window).styleMask.contains(.fullScreen)
        if full != fullScreen { fullScreen = full }
        if window.toolbar?.isVisible == full { window.toolbar?.isVisible = !full }
        // A lifted tab whose drag never ended (the app lost the pointer) doesn't leave its pill on the screen.
        if lifted != nil, NSEvent.pressedMouseButtons & 1 == 0 { drop() }
        let group = window.tabGroup
        let windows = group?.windows ?? []
        let others = windows.filter { $0 !== window }
        if !others.isEmpty {
            lastGroup = group
            lastPeers = others.map(ClosedTabs.WeakWindow.init)
        } else if group !== lastGroup {
            lastGroup = group
            lastPeers = []
        }
        let next = (windows.count > 1 ? windows : [window]).map { tab in
            // An agent's file shows the name it was given with Rename Tab, if any (`FromAgents.rename`).
            let record = FromAgents.shared.record(for: NSDocumentController.shared.document(for: tab)?.fileURL)
            return Tab(id: tab.windowNumber, title: record?.name ?? tab.title, selected: windows.count < 2 || tab === group?.selectedWindow,
                       edited: Self.edited(tab), sender: record?.sender)
        }
        if next != tabs { tabs = next }
        join(group)
        // The From agents window: no other file is made one of its tabs, and macOS doesn't bring its tabs back as
        // windows at launch (`FromAgents.openUnread` does, as one window).
        if sidebar?.get().agents == true {
            if window.tabbingIdentifier != FromAgents.tabbing { window.tabbingIdentifier = FromAgents.tabbing }
            if window.isRestorable { window.isRestorable = false }
        }
        // The system's bar is a titlebar accessory of its own, put back whenever the group changes.
        for accessory in window.titlebarAccessoryViewControllers where !accessory.isHidden && Self.holdsTabBar(accessory.view) {
            accessory.isHidden = true
        }
    }

    /// A page that saves itself never marks its window edited; its document knows.
    private static func edited(_ window: NSWindow) -> Bool {
        NSDocumentController.shared.document(for: window)?.isDocumentEdited ?? window.isDocumentEdited
    }

    private static func holdsTabBar(_ view: NSView) -> Bool {
        String(describing: type(of: view)) == "NSTabBar" || view.subviews.contains(where: holdsTabBar)
    }

    /// A thin line stands between two neighbours only when neither is the open tab: the open tab's pill is
    /// its own edge. (Three tabs with the middle one open have no line; a fourth brings one.)
    static func divides(after index: Int, in tabs: [Tab]) -> Bool {
        index >= 0 && index + 1 < tabs.count && !tabs[index].selected && !tabs[index + 1].selected
    }

    /// Where a tab dragged `distance` points along a row of tabs `step` points apart comes to rest.
    static func landing(from index: Int, dragged distance: CGFloat, step: CGFloat, count: Int) -> Int {
        guard step > 0 else { return index }
        return min(max(index + Int((distance / step).rounded()), 0), count - 1)
    }

    /// How far a row of `count` tabs `step` points apart, `room` points of it showing, is scrolled once the tab
    /// at `index` is in view: no further than it has to move, and never past the row's end.
    static func reveal(_ index: Int, of count: Int, step: CGFloat, room: CGFloat, from scroll: CGFloat) -> CGFloat {
        let lead = CGFloat(index) * step
        return min(max(min(scroll, max(CGFloat(count) * step - room, 0)), lead + step - room), lead)
    }

    private func tab(_ id: Int) -> NSWindow? {
        window?.windowNumber == id ? window : window?.tabGroup?.windows.first { $0.windowNumber == id }
    }
    func select(_ id: Int) {
        if let picked = tab(id) { window?.tabGroup?.selectedWindow = picked }
    }

    /// What a window's tabs have in common. The sidebar is the window's: open or closed, its folders, its search
    /// and its sizes are the same in every tab, though each tab is a window with a sidebar of its own. (With a
    /// sidebar each, a click on a tab opened or closed it.)
    struct Sidebar: Equatable {
        var shown = false
        var workspace = Workspace()
        var query = ""
        var width = SidebarColumn.savedWidth()
        var outlineHeight = OutlineSplit.savedHeight()
        var outlineExpanded = true
        var review: FolderReview?
        /// The From agents window's: the files agents sent, in place of the folders.
        var agents = false
    }

    /// This tab's sidebar as its page has it, and the way to give it another tab's.
    var sidebar: (get: () -> Sidebar, set: (Sidebar) -> Void)?

    /// This tab's sidebar changed: the window's other tabs take it.
    func tell(_ sidebar: Sidebar) {
        for other in window?.tabGroup?.windows ?? [] where other !== window { Self.models.object(forKey: other)?.sidebar?.set(sidebar) }
    }

    static func sidebar(of window: NSWindow?) -> Sidebar? { window.flatMap { models.object(forKey: $0) }?.sidebar?.get() }

    /// Whether a window is one of the From agents window's tabs.
    static func isAgents(_ window: NSWindow?) -> Bool {
        window.flatMap { models.object(forKey: $0) }.map { !$0.closed && $0.sidebar?.get().agents == true } ?? false
    }

    /// The From agents window, by one of its tabs, if it's open.
    static var agentsWindow: NSWindow? {
        (models.keyEnumerator().allObjects as? [NSWindow] ?? []).first(where: isAgents)
    }

    /// The order the tabs' windows were made in, and the tabs this one was last seen with.
    private static var made = 0
    private var born = 0
    private var peers = NSHashTable<NSWindow>.weakObjects()
    /// The open tab at the last reading.
    private weak var front: NSWindow?

    /// A tab that joins a window (a file opened from the Finder, Merge All Windows) takes the window's sidebar,
    /// from the tab that has been there longest. And the tab that comes to the front has its file list where
    /// the tab before left it.
    private func join(_ group: NSWindowTabGroup?) {
        guard let window, let sidebar else { return }
        let others = (group?.windows ?? []).filter { $0 !== window }
        if others.contains(where: { !peers.contains($0) }),
           let eldest = others.compactMap({ Self.models.object(forKey: $0) }).min(by: { $0.born < $1.born }), eldest.born < born,
           let theirs = eldest.sidebar?.get() {
            sidebar.set(theirs)
        }
        peers.removeAllObjects()
        others.forEach(peers.add)
        let open = group?.selectedWindow
        if open === window, let before = front, before !== window, others.contains(before) {
            let at = SidebarScroll.offset(in: before)
            SidebarScroll.restore(at, in: window)
            // Once more when the list is laid out: a tab behind the others lays nothing out.
            DispatchQueue.main.async { SidebarScroll.restore(at, in: window) }
        }
        front = open
    }
    /// As the tab's own close button: a page with unsaved edits asks first.
    func rename(_ id: Int) {
        guard let picked = tab(id), let document = NSDocumentController.shared.document(for: picked) else { return }
        select(id)
        guard let url = document.fileURL else { return document.save(nil) }
        let record = FromAgents.shared.record(for: url)
        Workspace.askName("Rename Tab", hint: Self.renameHint(url), placeholder: url.lastPathComponent, label: record == nil ? "File name" : "Name",
                          initial: record?.name ?? url.deletingPathExtension().lastPathComponent, button: "Rename") { typed in
            try Self.rename(document, to: typed)
        }
    }

    /// What Rename Tab does, said in its dialog.
    static func renameHint(_ url: URL) -> String {
        FromAgents.shared.record(for: url) == nil ? "This also renames the file on disk."
            : "Only the name Hashbrown shows changes. The agent’s file keeps its own."
    }

    /// Renames a tab's file on disk; an agent's file only in Hashbrown, never on disk (`FromAgents.rename`).
    static func rename(_ document: NSDocument, to typed: String) throws {
        guard let url = document.fileURL else { return }
        if let record = FromAgents.shared.record(for: url) { return FromAgents.shared.rename(record, to: typed) }
        let target = try Self.renameTarget(url, typed: typed)
        guard target.lastPathComponent != url.lastPathComponent else { return }
        guard document.fileURL == url else { throw CocoaError(.fileNoSuchFile) }
        let coordinator = NSFileCoordinator(filePresenter: document)
        var failure: NSError?
        var moveError: Error?
        coordinator.coordinate(writingItemAt: url, options: .forMoving, writingItemAt: target, options: [], error: &failure) { from, to in
            do {
                // NSDocument.move(to:) can replace another file.
                try FileManager.default.moveItem(at: from, to: to)
                coordinator.item(at: from, didMoveTo: to)
                document.fileURL = to
            } catch { moveError = error }
        }
        if let error = failure ?? moveError { throw error }
    }

    static func renameTarget(_ url: URL, typed: String) throws -> URL {
        var name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let ext = url.pathExtension
        if !ext.isEmpty && !name.lowercased().hasSuffix("." + ext.lowercased()) { name += "." + ext }
        return url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false)
    }

    func close(_ id: Int) { tab(id)?.performClose(nil) }
    func closeOthers(_ id: Int) {
        for other in window?.tabGroup?.windows ?? [] where other.windowNumber != id { other.performClose(nil) }
    }
    func new() { if let window { Self.newTab(after: window) } }

    /// The settings key of View → Tabs in Sidebar.
    static let inSidebar = "tabsInSidebar"
    /// Each window's model, for the sidebar its tabs share.
    /// (Not private: the checks ask it whether a closed tab's model is gone.)
    static let models = NSMapTable<NSWindow, WindowTabs>.weakToWeakObjects()

    /// A new blank page as the tab after a window's, with the window's sidebar. Hashbrown puts it in the row
    /// itself: macOS makes a new window a tab only where its own tab bar is showing, and that bar is hidden.
    static func newTab(after window: NSWindow) {
        SidebarOpen.handoff[nil] = sidebar(of: window)
        do {
            let document = try NSDocumentController.shared.openUntitledDocumentAndDisplay(true)
            guard let new = document.windowControllers.first?.window, new !== window, let group = window.tabGroup,
                  let index = group.windows.firstIndex(of: window) else { return }
            // Where the Mac's "prefer tabs" setting already made it a tab, it's moved to its place.
            if new.tabGroup === group { group.removeWindow(new) }
            group.insertWindow(new, at: index + 1)
            group.selectedWindow = new
        } catch {
            SidebarOpen.handoff[nil] = nil
            NSApp.presentError(error)
        }
    }

    func holds(_ id: Int) -> Bool { tab(id) != nil }

    /// Puts a tab at another place in the row. The open tab stays the open one.
    func move(_ id: Int, to index: Int) {
        guard let group = window?.tabGroup, let moved = tab(id), let from = group.windows.firstIndex(of: moved) else { return }
        let to = min(max(index, 0), group.windows.count - 1)
        guard to != from else { return }
        if moved !== group.selectedWindow {
            group.removeWindow(moved)
            group.insertWindow(moved, at: to)
        } else {
            // The open tab stays in the group and its neighbours pass to its other side: taken out even for a
            // moment, another tab is shown in its place, and its name was seen jumping into the title bar.
            let passed = from < to ? Array(group.windows[(from + 1)...to]) : Array(group.windows[to..<from].reversed())
            for other in passed {
                group.removeWindow(other)
                guard let at = group.windows.firstIndex(of: moved) else { return }
                group.insertWindow(other, at: from < to ? at : at + 1)
            }
        }
        read()
    }

    /// Gives a tab a window of its own.
    func pullOut(_ id: Int) {
        tab(id)?.moveTabToNewWindow(nil)
        read()
    }

    /// The tab a drag has lifted off the row, while it's a small pill under the pointer.
    @Published private(set) var lifted: Int?
    /// How far above or below where it was grabbed a dragged tab lifts off the row, and how far it turns into its window.
    static let lift: CGFloat = 22
    static let pop: CGFloat = 70

    /// Whether a lifted tab this far from the row becomes its window: mid-drag past `pop`, let go past `lift`.
    static func leaves(_ far: CGFloat, letGo: Bool) -> Bool { far > (letGo ? lift : pop) }

    private var pill: NSPanel?

    /// A drag has a tab `far` points above or below the row: a pill of its own follows the pointer, and `pop`
    /// points off it becomes the tab's window, which follows on until the button is let go.
    func lifting(_ id: Int, theme: HBTheme, width: CGFloat, far: CGFloat) {
        guard let moved = tab(id) else { return }
        if Self.leaves(far, letGo: false) { return leave(moved, following: true) }
        let size = NSSize(width: min(max(width, 120), 240), height: 32)
        if pill == nil {
            let made = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            made.isOpaque = false
            made.backgroundColor = .clear
            made.hasShadow = true
            made.level = .floating
            made.ignoresMouseEvents = true
            let shown = tabs.first { $0.id == id }
            made.contentView = NSHostingView(rootView: LiftedTab(title: shown?.title ?? moved.title, sender: shown?.sender, theme: theme))
            pill = made
            lifted = id
        }
        let at = NSEvent.mouseLocation
        pill?.setFrameOrigin(NSPoint(x: at.x - size.width / 2, y: at.y - size.height / 2))
        pill?.orderFront(nil)
    }

    /// The button is let go on a lifted tab: off the row it becomes its window there, back on it the tab it was.
    func letGo(_ id: Int, far: CGFloat) {
        guard lifted == id else { return }
        if Self.leaves(far, letGo: true), let moved = tab(id) { leave(moved, following: false) } else { drop() }
    }

    private func drop() {
        pill?.orderOut(nil)
        pill = nil
        lifted = nil
    }

    private func leave(_ moved: NSWindow, following: Bool) {
        drop()
        moved.moveTabToNewWindow(nil)
        // Every window's row reads its tabs again now: while the pointer still holds the window that left, no
        // event ends, and it would go on showing the tabs it left behind.
        NotificationCenter.default.post(name: NSApplication.didUpdateNotification, object: NSApp)
        let place = { let at = NSEvent.mouseLocation; moved.setFrameTopLeftPoint(NSPoint(x: at.x - moved.frame.width / 2, y: at.y + 14)) }
        place()
        guard following else { _ = Self.land(moved); return }
        // In a loop of its own, as the divider's drag is, and a turn of the run loop later, once the drag that
        // asked for this has returned. Over another window's top bar it's a tab again, and follows no further.
        DispatchQueue.main.async {
            var landed = false
            while NSEvent.pressedMouseButtons & 1 != 0,
                  let next = NSApp.nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true),
                  next.type != .leftMouseUp {
                if landed { continue }
                place()
                landed = Self.land(moved)
            }
        }
    }

    /// The window a held tab is over the top bar of: the frontmost under the pointer, if the pointer is in its bar.
    static func bar(under at: NSPoint, of windows: [(window: NSWindow, frame: NSRect)], height: CGFloat) -> NSWindow? {
        guard let under = windows.first(where: { $0.frame.contains(at) }), at.y > under.frame.maxY - height else { return nil }
        return under.window
    }

    /// A window held by its tab, over another window's top bar, joins that window's tabs: at the place under
    /// the pointer, as the open tab, and with that window's sidebar.
    private static func land(_ moved: NSWindow) -> Bool {
        let at = NSEvent.mouseLocation
        let others = NSApp.orderedWindows.filter { $0 !== moved && $0.isVisible }.map { (window: $0, frame: $0.frame) }
        guard let target = bar(under: at, of: others, height: TopBar.height), let theirs = models.object(forKey: target),
              let group = target.tabGroup else { return false }
        if let sidebar = theirs.sidebar?.get() { models.object(forKey: moved)?.sidebar?.set(sidebar) }
        var index = group.windows.count
        if let row = theirs.row, row.window === target, row.bounds.width > 0 {
            let x = row.convert(target.convertPoint(fromScreen: at), from: nil).x
            index = min(max(Int((x / row.bounds.width * CGFloat(index)).rounded()), 0), index)
        }
        group.insertWindow(moved, at: index)
        group.selectedWindow = moved
        NotificationCenter.default.post(name: NSApplication.didUpdateNotification, object: NSApp)
        return true
    }
}

/// Recently closed file tabs for this run of the app (File › Reopen Closed Tab, ⇧⌘T).
/// Recorded only once a close actually happens (`NSWindow.willCloseNotification`), never on a cancel at
/// the save prompt, and capped at 20.
@MainActor
final class ClosedTabs: ObservableObject {
    static let shared = ClosedTabs()
    static let limit = 20

    struct Entry {
        let url: URL
        weak var group: NSWindowTabGroup?
        let peers: [WeakWindow]

        /// The window this tab was closed in, if any of its tabs are still open.
        @MainActor var targetWindow: NSWindow? {
            if let selected = group?.selectedWindow, ClosedTabs.isOpen(selected) { return selected }
            if let any = group?.windows.first(where: ClosedTabs.isOpen) { return any }
            if let peer = peers.compactMap(\.window).first(where: ClosedTabs.isOpen) {
                return peer.tabGroup?.selectedWindow.flatMap { ClosedTabs.isOpen($0) ? $0 : nil } ?? peer
            }
            return nil
        }
    }

    final class WeakWindow {
        weak var window: NSWindow?
        init(_ window: NSWindow) { self.window = window }
    }

    @Published private(set) var entries: [Entry] = []

    var canReopen: Bool { !entries.isEmpty }
    var urls: [URL] { entries.map(\.url) }

    /// Records a file tab that just closed. Untitled tabs are never recorded.
    func record(_ url: URL, closedIn window: NSWindow?) {
        let peers = (window?.tabGroup?.windows ?? []).filter { $0 !== window }
        record(url, group: window?.tabGroup, peers: peers)
    }

    func record(_ url: URL, group: NSWindowTabGroup?, peers: [NSWindow]) {
        let file = url.standardizedFileURL
        entries.removeAll { $0.url == file }
        entries.append(Entry(url: file, group: group, peers: peers.map(WeakWindow.init)))
        if entries.count > Self.limit {
            entries.removeFirst(entries.count - Self.limit)
        }
    }

    /// Pops the most recently closed file that is still on disk (passing over any that have gone)
    /// and returns it with the window to reopen it in (the window it was closed in if still open,
    /// else the front document window).
    func next(front: NSWindow? = nil) -> (url: URL, target: NSWindow?)? {
        while let last = entries.popLast() {
            guard FileManager.default.fileExists(atPath: last.url.path) else { continue }
            let target = last.targetWindow ?? front ?? Self.frontDocumentWindow()
            return (last.url, target)
        }
        return nil
    }

    /// Reopens the most recently closed file tab as a tab after the open one.
    @discardableResult
    func reopen(front: NSWindow? = nil) -> URL? {
        guard let picked = next(front: front) else { return nil }
        SidebarOpen.open(picked.url, from: picked.target, newTab: true)
        return picked.url
    }

    func clear() {
        entries = []
    }

    private static func isOpen(_ window: NSWindow) -> Bool {
        if let model = WindowTabs.models.object(forKey: window) { return !model.closed }
        return window.isVisible || NSDocumentController.shared.document(for: window) != nil
    }

    private static func frontDocumentWindow() -> NSWindow? {
        if let key = NSApp.keyWindow, NSDocumentController.shared.document(for: key) != nil { return key }
        if let visible = NSApp.orderedWindows.first(where: { $0.isVisible && NSDocumentController.shared.document(for: $0) != nil }) {
            return visible
        }
        return NSDocumentController.shared.documents.first?.windowControllers.first?.window
    }
}

/// A tab lifted off the row: its icon and name in a pill of the page's colour.
private struct LiftedTab: View {
    let title: String
    let sender: AgentSender?
    let theme: HBTheme

    var body: some View {
        HStack(spacing: 7) {
            TabIcon(sender: sender)
            Text(title).font(Typography.current.interfaceFont(weight: .medium)).lineLimit(1).truncationMode(.tail)
            ModelTag(model: sender?.model)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color(nsColor: theme.ink))
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Capsule().fill(Color(nsColor: theme.paper)))
        .overlay(Capsule().fill(Color(nsColor: theme.ink).opacity(0.1)))
        .overlay(Capsule().strokeBorder(Color(nsColor: theme.ink).opacity(0.18)))
    }
}

/// The row of tabs in the top bar: one flat capsule holding every tab, the open one a lighter pill. A tab
/// is dragged along the row to reorder it, and down or up off the row: first as a pill under the pointer, then
/// as a window of its own, which follows the pointer too (`WindowTabs.lifting`).
struct TabStrip: View {
    @ObservedObject private var app = AppState.shared
    let theme: HBTheme
    @ObservedObject var tabs: WindowTabs
    /// The tabs are listed in the sidebar (`OpenTabs`), and the bar is left empty.
    var listed = false
    /// The bar is a pane of its own, which is the tabs' ground.
    var plain = false
    var fontPreview: Typography?
    @State private var hovered: Int?
    /// The tab being dragged, and how far.
    @State private var drag: (id: Int, by: CGSize)?
    /// The row's width, for how far apart its tabs are.
    @State private var width: CGFloat = 0
    /// A tab's height: the row's capsule is this and its padding.
    private static let height: CGFloat = 32
    /// A tab is never narrower than this, so its name shows: more tabs than fit at this width scroll.
    static let narrowest: CGFloat = 140
    /// Nor wider than this: the tabs leave the rest of the bar free.
    private static let widest: CGFloat = 220

    private var ink: Color { Color(nsColor: theme.ink) }
    private var step: CGFloat { tabs.tabs.isEmpty ? 0 : width / CGFloat(tabs.tabs.count) }

    var body: some View {
        GeometryReader { bar in
            HStack(spacing: 8) {
                if !listed {
                    let count = CGFloat(tabs.tabs.count)
                    // What the bar leaves the tabs: its padding, the capsule's, the + and the gap before it.
                    let room = max(bar.size.width - 24 - 6 - 8 - 30, 0)
                    // The tabs share the room, as wide as `widest` each; more than fit at their narrowest scroll,
                    // and the + stays where it can be reached.
                    let each = min(max((room - (count - 1)) / max(count, 1), Self.narrowest), Self.widest)
                    let shown = max(min(room, each * count + count - 1), 0)
                    // shortcut: a tab dragged along the row doesn't scroll it; scroll while dragging when someone
                    // reorders past the row's end.
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(Array(tabs.tabs.enumerated()), id: \.element.id) { index, tab in
                                pill(tab, at: index, width: each)
                                if index + 1 < tabs.tabs.count {
                                    Rectangle().fill(ink.opacity(drag == nil && WindowTabs.divides(after: index, in: tabs.tabs) ? 0.16 : 0))
                                        .frame(width: 1, height: 16)
                                }
                            }
                        }
                        .background(GeometryReader { row in Color.clear.onChange(of: row.size.width, initial: true) { _, new in width = new } })
                        .background(TabsScroll(tabs: tabs, open: tabs.tabs.firstIndex(where: \.selected), count: tabs.tabs.count, step: each + 1, room: shown))
                    }
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .frame(width: shown)
                    .clipShape(Capsule())
                    .padding(3)
                    .background(Capsule().fill(ink.opacity(plain ? 0 : 0.06)))
                    .background(TabsWindow(tabs: tabs, row: true))
                    NewTabButton(theme: theme) { tabs.new() }
                }
                // What's left of the bar is the window's to be dragged by.
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(width: bar.size.width, height: bar.size.height, alignment: .leading)
        }
        .frame(minWidth: listed ? 0 : 150)
        .clipped()
        .background(TabsWindow(tabs: tabs, row: false))
    }

    /// How far a tab is drawn from its place: the dragged one follows the pointer, and the ones it passes make room.
    private func shift(_ index: Int) -> CGFloat {
        guard let drag, let from = tabs.tabs.firstIndex(where: { $0.id == drag.id }) else { return 0 }
        if index == from { return drag.by.width }
        let to = WindowTabs.landing(from: from, dragged: drag.by.width, step: step, count: tabs.tabs.count)
        if from < index, index <= to { return -step }
        if to <= index, index < from { return step }
        return 0
    }

    private func pill(_ tab: WindowTabs.Tab, at index: Int, width: CGFloat) -> some View {
        let dragged = drag?.id == tab.id
        let pointed = hovered == tab.id && drag == nil
        return HStack(spacing: 7) {
            TabIcon(sender: tab.sender)
            Text(tab.title).font((fontPreview ?? app.typography).interfaceFont(weight: tab.selected ? .medium : .regular)).lineLimit(1).truncationMode(.tail)
            ModelTag(model: tab.sender?.model)
            Spacer(minLength: 0)
            TabClose(tab: tab, tabs: tabs, pointed: pointed)
        }
        .foregroundStyle(tab.selected ? ink : Color(nsColor: theme.muted))
        .padding(.leading, 12)
        .padding(.trailing, 7)
        .frame(width: width, height: Self.height)
        .background(Capsule().fill(ink.opacity(tab.selected ? 0.1 : pointed || dragged ? 0.05 : 0)))
        .overlay(Capsule().strokeBorder(ink.opacity(tab.selected ? 0.12 : 0)).allowsHitTesting(false))
        .contentShape(Capsule())
        // Lifted off the row, the tab is the pill under the pointer; its place in the row is kept, dimmed.
        .opacity(tabs.lifted == tab.id ? 0.3 : 1)
        .offset(x: shift(index))
        .zIndex(dragged ? 1 : 0)
        .animation(dragged ? nil : .easeOut(duration: 0.15), value: shift(index))
        .onTapGesture { tabs.select(tab.id) }
        .gesture(DragGesture(minimumDistance: 6)
            .onChanged { now in
                guard tabs.holds(tab.id) else { return }
                let far = abs(now.translation.height)
                // Once lifted it stays a pill, back over the row too, until the button is let go. A window's
                // only tab lifts too: it takes its window to another window's tabs.
                if tabs.lifted == tab.id || far > WindowTabs.lift {
                    drag = nil
                    tabs.lifting(tab.id, theme: theme, width: step, far: far)
                } else {
                    drag = (tab.id, now.translation)
                }
            }
            .onEnded { end in
                if tabs.lifted == tab.id { return tabs.letGo(tab.id, far: abs(end.translation.height)) }
                guard drag != nil else { return }
                drag = nil
                tabs.move(tab.id, to: WindowTabs.landing(from: index, dragged: end.translation.width, step: step, count: tabs.tabs.count))
            })
        .onHover { hovered = $0 ? tab.id : (hovered == tab.id ? nil : hovered) }
        .contextMenu { TabMenu(tab: tab, tabs: tabs) }
        .help(tab.title)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tab.edited ? "\(tab.title), edited" : tab.title)
        .accessibilityAddTraits(tab.selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { tabs.select(tab.id) }
    }
}

/// The dot of unsaved edits at a tab's trailing end, and its close button while the pointer is over the tab.
private struct TabClose: View {
    let tab: WindowTabs.Tab
    let tabs: WindowTabs
    let pointed: Bool
    var body: some View {
        Button { tabs.close(tab.id) } label: {
            Image(systemName: pointed ? "xmark" : "circle.fill")
                .font(.system(size: pointed ? 10 : 7, weight: .bold))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(pointed || tab.edited ? 1 : 0)
        .allowsHitTesting(pointed)
        .accessibilityLabel("Close \(tab.title)")
    }
}

/// A tab's own menu, in the row and in the sidebar's list alike.
private struct TabMenu: View {
    let tab: WindowTabs.Tab
    @ObservedObject var tabs: WindowTabs
    var body: some View {
        Button("Rename Tab…") { tabs.rename(tab.id) }
        Divider()
        Button("Close Tab") { tabs.close(tab.id) }
        Button("Close Other Tabs") { tabs.closeOthers(tab.id) }.disabled(tabs.tabs.count < 2)
        Button("Move Tab to New Window") { tabs.pullOut(tab.id) }.disabled(tabs.tabs.count < 2)
    }
}

/// The plus that adds a tab: after the tabs in the top bar, and at the head of the sidebar's list of them.
struct NewTabButton: View {
    let theme: HBTheme
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "plus").font(.system(size: 13, weight: .medium)).frame(width: 30, height: 30).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color(nsColor: theme.muted))
        .help("New Tab (⌘T)")
        .accessibilityLabel("New Tab")
    }
}

/// The window's tabs as a list at the top of the sidebar, for View → Tabs in Sidebar: a row to a tab, the open
/// one in the pill the open file has among the folders below. While it shows, the top bar has no tabs.
struct OpenTabs: View {
    @ObservedObject var tabs: WindowTabs
    let theme: HBTheme
    @State private var hovered: Int?
    static let row: CGFloat = 28
    /// How much of the sidebar the list takes: its title's row, its rows, and the line under them.
    static func height(_ tabs: Int) -> CGFloat { 30 + CGFloat(min(tabs, 8)) * row + 7 }

    var body: some View {
        let tint = Color(nsColor: theme.primary)
        VStack(spacing: 0) {
            HStack {
                Text("Open").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                NewTabButton(theme: theme) { tabs.new() }
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)
            // shortcut: past eight tabs the list scrolls in eight rows, so the folders keep their room; a height the person sets when that's asked for.
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(tabs.tabs) { tab in
                        let pointed = hovered == tab.id
                        HStack(spacing: 7) {
                            TabIcon(sender: tab.sender, width: 18)
                            Text(tab.title).lineLimit(1).truncationMode(.middle)
                            ModelTag(model: tab.sender?.model)
                            Spacer(minLength: 0)
                            TabClose(tab: tab, tabs: tabs, pointed: pointed)
                        }
                        .padding(.leading, 12)
                        .padding(.trailing, 6)
                        .frame(height: Self.row)
                        .background(Capsule().fill(tint.opacity(tab.selected ? 0.2 : pointed ? 0.08 : 0))
                            .overlay(Capsule().strokeBorder(tint.opacity(tab.selected ? 0.4 : 0))))
                        .contentShape(Capsule())
                        .onTapGesture { tabs.select(tab.id) }
                        .onHover { hovered = $0 ? tab.id : (hovered == tab.id ? nil : hovered) }
                        .contextMenu { TabMenu(tab: tab, tabs: tabs) }
                        .help(tab.title)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel(tab.edited ? "\(tab.title), edited" : tab.title)
                        .accessibilityAddTraits(tab.selected ? [.isButton, .isSelected] : .isButton)
                        .accessibilityAction { tabs.select(tab.id) }
                    }
                }
                .padding(.horizontal, 10)
            }
            .frame(height: CGFloat(min(tabs.tabs.count, 8)) * Self.row)
            Divider().padding(.top, 6)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open tabs")
    }
}

/// Tells the tabs which window they're in (`row` false, always in the bar), or where their capsule is (`row`
/// true, there only while the tabs are in the bar).
private struct TabsWindow: NSViewRepresentable {
    let tabs: WindowTabs
    let row: Bool
    func makeNSView(context: Context) -> NSView { TabsHook(tabs, row: row) }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// Keeps the row of tabs at the same place in every tab of a window, and the open tab in view. It lies behind
/// the tabs, inside the row's scroll view.
private struct TabsScroll: NSViewRepresentable {
    let tabs: WindowTabs
    /// The open tab's place in the row, of how many, how far apart they are, and how much of the row shows.
    let open: Int?
    let count: Int
    let step: CGFloat
    let room: CGFloat
    func makeNSView(context: Context) -> TabsScrollHook { TabsScrollHook(tabs) }
    func updateNSView(_ view: TabsScrollHook, context: Context) { view.show(open, of: count, step: step, room: room) }
}

final class TabsScrollHook: NSView {
    let tabs: WindowTabs
    private var watches: [NSObjectProtocol] = []
    private var applying = false
    private var shown: [CGFloat] = []
    init(_ tabs: WindowTabs) { self.tabs = tabs; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("not from a nib") }
    deinit { watches.forEach(NotificationCenter.default.removeObserver) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        tabs.scroller = window == nil ? nil : self
        watches.forEach(NotificationCenter.default.removeObserver)
        watches = []
        guard window != nil, let scroll = enclosingScrollView, let row = scroll.documentView else { return }
        let clip = scroll.contentView
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        row.postsFrameChangedNotifications = true
        func watch(_ name: Notification.Name, _ view: NSView, _ act: @escaping @MainActor (TabsScrollHook) -> Void) {
            watches.append(NotificationCenter.default.addObserver(forName: name, object: view, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { if let self { act(self) } }
            })
        }
        // Scrolled by hand, in the tab that shows. (The scroll view is looked up, not held: it holds this.)
        watch(NSView.boundsDidChangeNotification, clip) { hook in
            if !hook.applying, hook.tabs.inFront, let place = hook.enclosingScrollView?.contentView.bounds.minX { hook.tabs.scroll = place }
        }
        // A tab behind takes the row's place once it has the row's size: until then its own row stops short.
        watch(NSView.frameDidChangeNotification, clip) { $0.apply() }
        watch(NSView.frameDidChangeNotification, row) { $0.apply() }
        apply()
    }

    /// Puts this tab's row where the window's row is.
    func apply() {
        guard let scroll = enclosingScrollView, let row = scroll.documentView else { return }
        let clip = scroll.contentView
        let place = min(max(tabs.scroll, 0), max(row.frame.width - clip.bounds.width, 0))
        guard abs(clip.bounds.minX - place) > 0.5 else { return }
        applying = true
        clip.scroll(to: NSPoint(x: place, y: clip.bounds.minY))
        scroll.reflectScrolledClipView(clip)
        applying = false
    }

    /// The open tab comes into view when it, the tabs or the row's room change, not at every drawing: the row
    /// stays where it was scrolled to by hand.
    func show(_ open: Int?, of count: Int, step: CGFloat, room: CGFloat) {
        let now = [CGFloat(open ?? -1), CGFloat(count), step, room]
        guard now != shown else { return }
        shown = now
        if let open, tabs.inFront { tabs.scroll = WindowTabs.reveal(open, of: count, step: step, room: room, from: tabs.scroll) }
    }
}

final class TabsHook: NSView {
    let tabs: WindowTabs
    let row: Bool
    init(_ tabs: WindowTabs, row: Bool) { self.tabs = tabs; self.row = row; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("not from a nib") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if row { tabs.row = window == nil ? nil : self } else { tabs.attach(window) }
    }
}
