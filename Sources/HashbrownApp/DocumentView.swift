import AppKit
import SwiftUI

struct DocumentView: View {
    @Binding var document: HashbrownDocument
    var fileURL: URL?
    @StateObject private var page = PageController()
    @ObservedObject private var app = AppState.shared
    @State private var width: CGFloat = 0
    @State private var workspace = Workspace()
    /// The window's folders survive a relaunch with the window. A new window starts with none.
    @SceneStorage("hbWorkspace") private var savedWorkspace = Data()
    @State private var showsSidebar = false
    /// The window's tabs, for the top bar and for the sidebar's list of them.
    @StateObject private var tabs = WindowTabs()
    /// View → Tabs in Sidebar: with the sidebar showing, the tabs are a list at its top and not in the top bar.
    @AppStorage(WindowTabs.inSidebar, store: .hashbrown) private var tabsInSidebar = false
    @AppStorage(TopBar.wash, store: .hashbrown) private var barWash = true
    private var tabsListed: Bool { tabsInSidebar && showsSidebar }
    @State private var sidebarWidth = SidebarColumn.savedWidth()
    /// The window's width; `width` is the page's column.
    @State private var fullWidth: CGFloat = 0
    @State private var sidebarQuery = ""
    @State private var outlineHeight = OutlineSplit.savedHeight()
    @State private var outlineExpanded = true
    /// This is the From agents window: its sidebar lists the files agents sent (`FromAgents`).
    @State private var agents = false
    @State private var searchRequests = 0
    @State private var savingWorkspace = false
    /// When the user picks "Save…" while switching away from unsaved folders, the workspace to switch to once saved.
    @State private var switchAfterSave: Workspace?
    /// The share of the row the Markdown or Compare has beside the page.
    @State private var besideShare: CGFloat = 0.5
    /// How wide the version history beside the page is, between 260 and 380 points.
    @State private var historyWidth: CGFloat = 300
    @State private var aboutSpot = false
    /// What `take` has just set, so it isn't told back to the tab it came from, or taken for a folder added here.
    @State private var taken = Taken()
    final class Taken {
        var sidebar: WindowTabs.Sidebar?
        var workspace: Workspace?
    }

    init(document: Binding<HashbrownDocument>, fileURL: URL?) {
        _document = document
        self.fileURL = fileURL
        // A tab opened from a window has that window's sidebar from its first frame (only the first value counts).
        if let handed = SidebarOpen.handoff[fileURL] {
            _showsSidebar = State(initialValue: handed.shown)
            _workspace = State(initialValue: handed.workspace)
            _sidebarQuery = State(initialValue: handed.query)
            _sidebarWidth = State(initialValue: handed.width)
            _outlineHeight = State(initialValue: handed.outlineHeight)
            _outlineExpanded = State(initialValue: handed.outlineExpanded)
            _agents = State(initialValue: handed.agents)
        }
    }

    /// The least room for the page and a pane beside it, each about 320 points.
    static let roomForTwoPanes: CGFloat = 640
    static let pageLeast: CGFloat = 320

    /// The sidebar beside the page. The window itself is the sidebar's ground, up to its top where the window's
    /// buttons are, and two panes are set into it with a thin edge all round, the sidebar showing or not (the
    /// owner, 2026-12-09): a small one for the top bar, with the theme's wash in it and nowhere else, and the
    /// page's under it. Settings → Appearance turns the wash off (`TopBar.wash`), and the bar's pane with it:
    /// the bar is then straight on the window. A split of the
    /// app's own: the system's draws the sidebar as a glass panel floating on the page, the other way round.
    /// All of it reaches the window's top: the system's toolbar is empty (`WindowTabbing`), and the top bar
    /// is drawn in its strip.
    private var split: some View {
        SidebarSplit(sidebar: sidebarWidth) {
            if showsSidebar {
                HStack(spacing: 0) {
                    DocumentSidebar(workspace: $workspace, query: $sidebarQuery, current: fileURL, searchRequests: searchRequests,
                                    page: page, outlineHeight: $outlineHeight, outlineExpanded: $outlineExpanded, tabs: tabsListed ? tabs : nil, agents: agents,
                                    onSaveWorkspace: { next in switchAfterSave = next; savingWorkspace = true })
                        .font((page.fontPreview ?? app.typography).interfaceFont())
                        .scrollContentBackground(.hidden)
                        .frame(maxWidth: .infinity)
                        // Under the window's buttons and the sidebar's own.
                        .padding(.top, TopBar.height)
                    // A drag starts from the width the sidebar has, which a narrow window can make less than the one asked for.
                    // (The page's pane stands an edge in from the window's right side.)
                    PaneDivider(width: fullWidth - width - Self.edge - PaneDivider.thickness, theme: page.theme, ground: BarWash.ground(page.theme)) {
                        sidebarWidth = SidebarColumn.width($0)
                    }
                    .frame(width: PaneDivider.thickness)
                }
            }
            // Less round than the window's own corner, as Rex's panes are (the owner, 2026-12-09: 12 was too round).
            let shape = RoundedRectangle(cornerRadius: 8)
            VStack(spacing: 0) {
                // Without the sidebar the bar starts after the window's buttons and the sidebar's, which are
                // then inside its pane.
                TopBar(page: page, tabs: tabs, tabsListed: tabsListed, paned: barWash, compactSupporter: fullWidth < 1180, onAbout: { aboutSpot = true })
                    .padding(.leading, showsSidebar ? 0 : lead - (barWash ? Self.edge : 0))
                    .background {
                        if barWash { ZStack { shape.fill(Color(nsColor: page.theme.paper)); ThemeWash(theme: page.theme).clipShape(shape) }.padding(.vertical, Self.barInset) }
                    }
                    .overlay { if barWash { shape.strokeBorder(panelEdge).padding(.vertical, Self.barInset).allowsHitTesting(false) } }
                    .padding(.leading, barWash && !showsSidebar ? Self.edge : 0)
                    .padding(.trailing, barWash ? Self.edge : 0)
                detailColumn
                    // The shape, not the bare colour: a colour as a background reaches up into the top strip,
                    // over the bar, and took every click on the tabs (seen on macOS 27).
                    .background { shape.fill(Color(nsColor: page.theme.paper)) }
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(panelEdge).allowsHitTesting(false) }
                    .padding(.leading, showsSidebar ? 0 : Self.edge)
                    .padding([.trailing, .bottom], Self.edge)
                // The page's least width, where the top bar's own isn't more; the window's follows, and the
                // sidebar narrows before the page does. (A least width on the stack itself would let the window
                // go narrower than the bar.)
                Color.clear.frame(width: Self.pageLeast, height: 0)
            }
        }
        // The sidebar's button keeps its place beside the window's buttons, the sidebar showing or not.
        .overlay(alignment: .topLeading) {
            BarButton(symbol: "sidebar.leading", name: "Sidebar", help: "Show or hide this window’s folders (⌃⌘S)", theme: page.theme) { showsSidebar.toggle() }
                .frame(height: TopBar.height)
                .padding(.leading, lead - BarButton.side - 4)
        }
        .background(GeometryReader { geo in
            Color.clear.onChange(of: geo.size.width, initial: true) { _, new in fullWidth = new }
        })
        .ignoresSafeArea(edges: .top)
        .background(Color(nsColor: BarWash.ground(page.theme)).ignoresSafeArea())
        // The page's name is on its tab.
        .modifier(NoBarTitle())
        .onChange(of: sidebarWidth) { _, width in UserDefaults.hashbrown.set(Double(width), forKey: SidebarColumn.key) }
    }

    /// Where the top bar starts without the sidebar: after the window's buttons and the sidebar's, and in full
    /// screen, where the window has no buttons, after the sidebar's alone.
    private var lead: CGFloat { tabs.fullScreen ? BarButton.side + 16 : TopBar.lead }

    /// The window's ground showing round the panes, and above and below the top bar's.
    static let edge: CGFloat = 7
    private static let barInset: CGFloat = 6

    private var panelEdge: Color { Color(nsColor: page.theme.ink).opacity(0.14) }

    private var detailColumn: some View {
        VStack(spacing: 0) {
            documentStack
            if page.reloadNotice != nil { ReloadPill(page: page).padding(.vertical, 6) }
        }
            .overlay(alignment: .top) {
                if let step = page.palette { PaletteHost(page: page, workspace: $workspace, start: step).id(step) }
            }
            .background(GeometryReader { geo in
                Color.clear.onChange(of: geo.size.width, initial: true) { _, new in width = new }
            })
    }

    var body: some View {
        split
        .modifier(DocumentChrome(page: page, tabs: tabs, document: $document, fileURL: fileURL, aboutSpot: $aboutSpot))
        .focusedSceneValue(\.sidebarShown, $showsSidebar)
        .focusedSceneObject(page)
        .focusedSceneValue(\.workspace, $workspace)
        .focusedSceneValue(\.saveWorkspace, workspace.folders.isEmpty ? nil : { switchAfterSave = nil; savingWorkspace = true })
        .sheet(isPresented: $savingWorkspace, onDismiss: { switchAfterSave = nil }) {
            let pending = switchAfterSave.flatMap { next in
                app.workspaces.contains(where: { $0.name == next.name }) ? nil : next
            }
            SaveWorkspaceSheet(workspace: workspace, theme: page.theme, saved: app.workspaces + (pending.map { [$0] } ?? [])) { name in
                var current = workspace
                current.name = name
                app.saveWorkspace(current)
                if let next = switchAfterSave {
                    switchAfterSave = nil
                    if let nextName = next.name, !app.workspaces.contains(where: { $0.name == nextName }) {
                        app.saveWorkspace(next)
                    }
                    sidebarQuery = ""
                    workspace = next
                } else {
                    workspace = current
                }
            }
        }
        .focusedSceneValue(\.searchSidebar, {
            showsSidebar = true
            searchRequests += 1
        })
        // The sidebar is the window's: what this tab changes in it, the window's other tabs take, and not back.
        .onChange(of: sidebar) { _, new in
            if taken.sidebar == new { taken.sidebar = nil } else { tabs.tell(new) }
        }
        .onChange(of: page.folderReview) { _, review in
            if review != nil, workspace.folders.isEmpty, workspace.pinned.isEmpty { showsSidebar = true }
        }
        .onAppear {
            let handed = SidebarOpen.take(fileURL)
            if let handed { page.folderReview = handed.review }
            tabs.sidebar = (get: { sidebar }, set: take)
            let page = self.page
            tabs.fileURL = { [weak page] in page?.fileURL }
            tabs.switchWorkspace = { next in
                sidebarQuery = ""
                workspace = next
            }
            tabs.saveWorkspaceThenSwitch = { next in switchAfterSave = next; savingWorkspace = true }
            workspace = linked(handed?.workspace ?? (try? JSONDecoder().decode(Workspace.self, from: savedWorkspace)) ?? Workspace())
            wire()
            if let fileURL {
                ReadRecord.mark(fileURL)
                FromAgents.shared.seen(fileURL, text: document.text)
                AgentChats.shared.load(fileURL)
            }
        }
        // A pane beside the page in a window too narrow for it and the sidebar too: the sidebar goes, not the page,
        // which was left a sliver (240 points of an 820-point window).
        .onChange(of: page.showSource || page.showDiff || page.showHistory || page.showSpellingReview || page.showChat) { _, beside in
            if beside, showsSidebar, width < DocumentView.roomForTwoPanes { showsSidebar = false }
        }
        .onChange(of: workspace) { old, new in
            wire()
            page.folderReview?.updateHidden(new.hidden)
            savedWorkspace = (try? JSONEncoder().encode(new)) ?? Data()
            // A folder or pin added here shows the sidebar; changes taken from another tab come with theirs as it is.
            if taken.workspace == new { taken.workspace = nil }
            else if new.folders.count > old.folders.count || new.pinned.count > old.pinned.count { showsSidebar = true }
            // Only this window's own changes; loading or saving it under a name changes the name.
            if old.name == new.name { app.updateWorkspace(new) }
        }
        // A relaunch can hand the window its saved folders after it has appeared.
        .onChange(of: savedWorkspace) { _, data in
            if let restored = try? JSONDecoder().decode(Workspace.self, from: data), restored != workspace { workspace = linked(restored) }
        }
        // Another window changed or deleted the saved workspace this one shows.
        .onChange(of: app.workspaces) { _, _ in
            let next = linked(workspace)
            if next != workspace { workspace = next }
        }
    }

    private var sidebar: WindowTabs.Sidebar {
        .init(shown: showsSidebar, workspace: workspace, query: sidebarQuery, width: sidebarWidth,
              outlineHeight: outlineHeight, outlineExpanded: outlineExpanded, review: page.folderReview, agents: agents)
    }

    /// Another tab of this window changed the sidebar, or this tab has just joined the window.
    private func take(_ theirs: WindowTabs.Sidebar) {
        guard theirs != sidebar else { return }
        taken.sidebar = theirs
        if theirs.workspace != workspace { taken.workspace = theirs.workspace }
        showsSidebar = theirs.shown
        workspace = theirs.workspace
        sidebarQuery = theirs.query
        sidebarWidth = theirs.width
        outlineHeight = theirs.outlineHeight
        outlineExpanded = theirs.outlineExpanded
        page.folderReview = theirs.review
        agents = theirs.agents
    }

    /// The saved copy of a named workspace, which another window may have changed. One that's been deleted comes
    /// back unnamed, so this window's folders stay but no longer save anywhere.
    private func linked(_ workspace: Workspace) -> Workspace {
        guard let name = workspace.name else { return workspace }
        if let saved = app.workspaces.first(where: { $0.name == name }) { return saved }
        if let rename = app.lastWorkspaceRename, rename.from == name,
           let saved = app.workspaces.first(where: { $0.name == rename.to }) { return saved }
        var unlinked = workspace
        unlinked.name = nil
        return unlinked
    }

    /// What the page needs from its window: the sidebar's folders, for links to files in them, and a way to
    /// open a link or step through Folder Review in this tab.
    private func wire() {
        page.workspaceFolders = workspace.folders
        page.workspaceTrees = FolderTrees.listing(json: workspace.includeJSON, html: workspace.includeHTML, hidden: workspace.hidden)
        page.openFile = { [weak page] url, anchor, newTab in
            if let anchor { Anchors.pending[url.standardizedFileURL] = anchor }
            SidebarOpen.open(url, from: page?.textView?.window, newTab: newTab, replaceNamed: true)
            NotificationCenter.default.post(name: Anchors.arrived, object: nil)
        }
    }

    /// One panel at the page's right at a time: the chat, the spelling review or the history.
    private var hasSidePanel: Bool { page.showChat || page.showSpellingReview || (page.showHistory && page.kind == .markdown) }

    private var documentStack: some View {
        VStack(spacing: 0) {
            if let review = page.folderReview {
                FolderReviewStrip(review: review, page: page, current: fileURL)
            }
            if agents { AgentStrip(page: page, current: fileURL) }
            if page.editing, page.kind == .markdown {
                EditBar(page: page)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 8)
            }
            if page.showHistory, page.kind == .markdown {
                HistoryStrip(page: page)
            }
            if page.kind == .json {
                JSONBar(page: page)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                if let problem = page.jsonProblem {
                    JSONProblemBanner(problem: problem) { page.revealJSONProblem() }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 8)
                }
            }
            if page.kind == .html {
                HStack {
                    Picker("HTML view", selection: $page.htmlSource) {
                        Text("Preview").tag(false)
                        Text("Source").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                    Spacer()
                    Text(page.htmlHiddenNote ?? "Scripts, forms, frames and external resources are blocked")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help("Hashbrown runs no scripts and loads nothing from the web. Open in Browser shows the page as its author made it.")
                    Button("Open in Browser") { if let fileURL { HTMLFileView.openInBrowser(fileURL) } }
                        .disabled(fileURL == nil || HTMLFileView.browser() == nil)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            Group {
                if page.kind == .html, !page.htmlSource {
                    HTMLFileView(source: page.sourceText, fileURL: fileURL, zoom: page.zoom)
                        .overlay(alignment: .topTrailing) { findBar }
                        .overlay(alignment: .bottomTrailing) { WordCountOverlay(page: page) }
                        .overlay {
                            if !page.htmlHasStaticContent {
                                VStack(spacing: 12) {
                                    Text("Nothing static to preview").font(.headline)
                                    Text(HTMLFilePreview.blankPreviewExplanation(page.sourceText))
                                        .foregroundStyle(.secondary)
                                    Button("Show Source") { page.htmlSource = true }
                                }
                                .multilineTextAlignment(.center)
                                .padding(24)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                            }
                        }
                } else {
                    // One row for every view of the page, so the page stays as the panes beside it come and go: each
                    // used to make the page again, back at the top. The Markdown or Compare has a share of the row
                    // and a divider of the app's own (`PaneDivider`). In SwiftUI's split with the page, the pane
                    // opened at whatever share SwiftUI worked out: all but 100 points of the window with folders
                    // in the sidebar, 240 when the Markdown took Compare's place.
                    GeometryReader { row in
                        HStack(spacing: 0) {
                            if page.kind == .markdown, page.showSource || page.showDiff {
                                let room = row.size.width - PaneDivider.thickness
                                let pane = besideWidth(in: room)
                                Group {
                                    if page.showSource {
                                        SourcePane(page: page)
                                    } else {
                                        ComparePane(page: page)
                                    }
                                }
                                .frame(width: pane)
                                PaneDivider(width: pane, theme: page.theme) { besideShare = $0 / max(1, room) }
                                    .frame(width: PaneDivider.thickness)
                            }
                            pageView.frame(minWidth: hasSidePanel ? 0 : nil)
                            // With a divider of the app's own too. The system's split view reached up over the
                            // top bar, which ends where the system's toolbar would, and took the pointer from the
                            // tabs: no hover, no drag (seen on macOS 26.7).
                            if hasSidePanel {
                                // The divider counts its pane from the left, and this pane is at the right: less than nothing.
                                let width = min(historyWidth, max(240, row.size.width - 220))
                                PaneDivider(width: -width, theme: page.theme, ground: page.theme.paper) { historyWidth = min(max(-$0, 260), 380) }
                                    .frame(width: PaneDivider.thickness)
                                    .overlay { Rectangle().fill(Color(nsColor: page.theme.rule)).frame(width: 1).allowsHitTesting(false) }
                                Group {
                                    if page.showChat {
                                        AgentChatPanel(page: page, fileURL: fileURL)
                                    } else if page.showSpellingReview {
                                        SpellingReviewPanel(page: page)
                                    } else if let history = page.localHistory {
                                        LocalHistoryPanel(page: page, history: history)
                                    } else {
                                        VersionHistoryPanel(page: page)
                                    }
                                }.frame(width: width)
                            }
                        }
                    }
                    // Half each whenever a pane opens, wherever the divider was dragged to before.
                    .onChange(of: [page.showSource, page.showDiff]) { _, _ in besideShare = 0.5 }
                }
            }
            .overlay(alignment: .top) {
                if page.scrolled {
                    LinearGradient(colors: [.black.opacity(page.theme.isDark ? 0.35 : 0.08), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 18)
                        .allowsHitTesting(false)
                }
            }
        }
        // Without the toolbar's own plain band, which covered the page's colour while the formatting bar showed.
        .toolbarBackground(.hidden, for: .windowToolbar)
        // Never nil: see AppState.macIsDark. The look of the theme on show, not of the setting: a theme that has
        // only a dark look (Dracula), picked for the light page, left the sidebar's names and the bar's icons
        // near black on its dark ground.
        .preferredColorScheme(page.theme.isDark ? .dark : .light)
        .tint(Color(nsColor: page.theme.accent))
    }

    /// How wide the pane beside the page is in `room` (the row without the divider): its share, never under 240
    /// points, and leaving the page 240 (with the history beside it, the 620 the two need).
    private func besideWidth(in room: CGFloat) -> CGFloat {
        max(240, min(besideShare * room, room - (page.showHistory || page.showChat ? 620 : 240))).rounded()
    }

    private var pageView: some View {
        VStack(spacing: 0) {
            if app.typography.covers == .pinned, let cover = page.cover {
                GeometryReader { box in
                    Image(nsImage: cover).resizable().scaledToFill()
                        .frame(width: box.size.width, height: box.size.height).clipped()
                }.frame(height: 144)
            }
            PageRepresentable(page: page)
                .overlay(alignment: .topTrailing) { findBar }
                .overlay(alignment: .bottomTrailing) { WordCountOverlay(page: page) }
        }
    }

    /// Find floats over the page's top corner, so the page stays where it is as it comes and goes; over the page
    /// alone, not the panes beside it (the history's own close button is at its top).
    @ViewBuilder private var findBar: some View {
        if page.showFind {
            FindBar(page: page)
                .padding(.top, 10)
                .padding(.trailing, 16)
        }
    }
}

/// Takes the window's title out of its top strip, where the app's own bar is drawn. (`WindowTabbing` hides it
/// too, for macOS 14; on macOS 27.3 that alone didn't hide it while the window had a toolbar of SwiftUI's.)
private struct NoBarTitle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.toolbar(removing: .title)
        } else {
            content
        }
    }
}

/// The app's own top bar, at the top of the page's panel and level with the window's buttons: the tabs, then
/// the supporter's spot, zoom, and the pill of Edit, Markdown Beside the Page and Changes. Drawn by the app
/// in the strip of the system's toolbar, which is empty: a row drawn there takes no click where that toolbar
/// has an item (seen on macOS 26.7).
struct TopBar: View {
    @ObservedObject var page: PageController
    let tabs: WindowTabs
    /// The tabs are in the sidebar's list, not here.
    var tabsListed = false
    /// The bar is a pane of its own with the theme's wash in it (`TopBar.wash`), so the row of tabs has no
    /// ground of its own.
    var paned = true
    /// The setting: the top bar as a pane with the theme's gradient in it, or straight on the window.
    static let wash = "topBarWash"
    /// The spot without its tagline, for windows too narrow for it.
    var compactSupporter: Bool
    var onAbout: () -> Void
    @ObservedObject private var app = AppState.shared

    /// The height of the system's toolbar strip, which keeps the window's buttons centred on the bar.
    static let height: CGFloat = 52
    /// The room the window's buttons and the sidebar's take at the left of a window with no sidebar showing.
    static let lead: CGFloat = 118

    var body: some View {
        HStack(spacing: 4) {
            TabStrip(theme: page.theme, tabs: tabs, listed: tabsListed, plain: paned, fontPreview: page.fontPreview)
            // The spot leaves the bar only with a key.
            if app.showsSupporter, let supporter = Supporter.current {
                SupporterPill(supporter: supporter, theme: page.theme, compact: compactSupporter, onAbout: onAbout)
                    .padding(.trailing, 6)
            }
            ZoomButton(page: page)
            ViewPillItem(page: page).fixedSize()
        }
        .padding(.trailing, 10)
        .frame(height: Self.height)
        .environment(\.colorScheme, page.theme.isDark ? .dark : .light)
    }
}

/// An icon in the top bar or beside the window's buttons: plain, in the bar's ink.
struct BarButton: View {
    let symbol: String
    let name: String
    let help: String
    let theme: HBTheme
    var dimmed = false
    let action: () -> Void
    static let side: CGFloat = 32

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15)).frame(width: Self.side, height: Self.side).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color(nsColor: theme.ink).opacity(dimmed ? 0.45 : 0.85))
        .help(help)
        .accessibilityLabel(name)
    }
}

/// The sidebar's column: how wide it may be, and the width it was last dragged to.
enum SidebarColumn {
    static let key = "sidebarWidth"
    static let narrowest: CGFloat = 180
    static let widest: CGFloat = 420

    static func savedWidth() -> CGFloat { width(CGFloat(UserDefaults.hashbrown.object(forKey: key) as? Double ?? 240)) }

    static func width(_ requested: CGFloat) -> CGFloat { max(narrowest, min(requested, widest)) }

    /// The width the sidebar gets in a row `row` wide: the one asked for, less where the page beside it would
    /// have under its least width, and never under the narrowest.
    static func width(_ requested: CGFloat, row: CGFloat, pageLeast: CGFloat) -> CGFloat {
        max(narrowest, min(width(requested), row - PaneDivider.thickness - pageLeast))
    }
}

/// The sidebar (with its divider) and the page in a row: the page keeps its least width, and the sidebar has
/// the width asked for out of what's left. Without the sidebar, the page has the row.
struct SidebarSplit: Layout {
    /// The sidebar's width as it was last dragged.
    var sidebar: CGFloat

    private func least(_ view: LayoutSubview, height: CGFloat?) -> CGFloat { view.sizeThatFits(ProposedViewSize(width: 0, height: height)).width }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let page = subviews.last else { return .zero }
        let least = least(page, height: proposal.height) + (subviews.count > 1 ? SidebarColumn.narrowest + PaneDivider.thickness : 0)
        return CGSize(width: max(proposal.width ?? least, least), height: proposal.height ?? page.sizeThatFits(proposal).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let page = subviews.last else { return }
        var side: CGFloat = 0
        if subviews.count > 1 {
            side = SidebarColumn.width(sidebar, row: bounds.width, pageLeast: least(page, height: bounds.height)) + PaneDivider.thickness
            subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: side, height: bounds.height))
        }
        page.place(at: CGPoint(x: bounds.minX + side, y: bounds.minY), proposal: ProposedViewSize(width: bounds.width - side, height: bounds.height))
    }
}

/// The line between the pane beside the page and the page, in a strip of its own that moves it: no text view has
/// the pointer while it's on the strip, and a drag keeps the resize cursor until the button is let go.
struct PaneDivider: NSViewRepresentable {
    static let thickness: CGFloat = 7
    /// The pane's width as it's drawn, which a drag starts from.
    let width: CGFloat
    let theme: HBTheme
    /// One colour for the whole strip and no line: the sidebar's, whose edge is the page's panel's own.
    var ground: NSColor?
    let resize: (CGFloat) -> Void

    func makeNSView(context: Context) -> PaneDividerView { PaneDividerView() }

    func updateNSView(_ view: PaneDividerView, context: Context) {
        view.width = width
        view.theme = theme
        view.ground = ground
        view.resize = resize
        view.needsDisplay = true
    }
}

final class PaneDividerView: NSView {
    var width: CGFloat = 0
    var theme = HBTheme.paper
    var ground: NSColor?
    var resize: ((CGFloat) -> Void)?

    /// The pane's colour up to the line and the page's after it, so the strip reads as the edges of the two.
    override func draw(_ dirtyRect: NSRect) {
        if let ground {
            ground.setFill()
            return bounds.fill()
        }
        let line = (bounds.midX - 0.5).rounded()
        theme.codeBackground.setFill()
        NSRect(x: 0, y: 0, width: line, height: bounds.height).fill()
        theme.paper.setFill()
        NSRect(x: line, y: 0, width: bounds.width - line, height: bounds.height).fill()
        theme.rule.setFill()
        NSRect(x: line, y: 0, width: 1, height: bounds.height).fill()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    // The drag is followed here, in a loop of its own, and not through mouseDragged: the text on each side asks
    // for its own cursor each time the drag lays it out again, and while this loop runs nothing hands it that
    // request. In the window's coordinates, since this view moves as the pane grows.
    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        let origin = event.locationInWindow.x, start = width
        window.disableCursorRects()
        NSCursor.resizeLeftRight.set()
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type != .leftMouseUp {
            resize?(start + next.locationInWindow.x - origin)
            NSCursor.resizeLeftRight.set()
        }
        window.discardEvents(matching: .cursorUpdate, before: nil)
        window.enableCursorRects()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .splitter }
    override func accessibilityLabel() -> String? { "Resize the pane beside the page" }
    override func accessibilityValue() -> Any? { Int(width) }
    override func accessibilityPerformIncrement() -> Bool { resize?(width + 20); return true }
    override func accessibilityPerformDecrement() -> Bool { resize?(width - 20); return true }
}

/// The page's lines against the version compared with, under a line that says which version that is. The line sits
/// below the bar's wash, where the pane's first lines were hidden.
struct ComparePane: View {
    @ObservedObject var page: PageController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(page.comparisonHeader)
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color(nsColor: page.theme.ink))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(page.comparisonHeader)
            Divider()
            DiffPane(lines: page.diff, theme: page.theme, title: page.comparisonTitle)
        }
        .background(Color(nsColor: page.theme.codeBackground))
    }
}

/// Not private: the checks draw it (`--history-pictures`).
struct HistoryStrip: View {
    @ObservedObject var page: PageController

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .foregroundStyle(Color(nsColor: page.theme.accent))
                .accessibilityHidden(true)
            if let local = page.localReview {
                Text(local).lineLimit(1)
            } else {
                Text("Compared with \(page.comparisonCommit?.shortHash ?? "last commit")")
                if let date = page.comparisonCommit?.date {
                    Text("· \(date.formatted(date: .abbreviated, time: .shortened))")
                }
            }
            Spacer()
            Text(HistoryText.count(page.reviewEdits.count, "edit") + (page.comparingWithLastCommit ? "" : " since this version"))
            // Named as the menu names them: a symbol alone was read out as "Go Up" and "Go Down".
            Button { page.jumpToChange(-1) } label: { Label("Previous Change", systemImage: "chevron.up").labelStyle(.iconOnly) }
                .help("Previous change (⌃⌘[)")
                .disabled(page.reviewEdits.isEmpty)
            Button { page.jumpToChange(1) } label: { Label("Next Change", systemImage: "chevron.down").labelStyle(.iconOnly) }
                .help("Next change (⌃⌘])")
                .disabled(page.reviewEdits.isEmpty)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 20)
        .frame(height: 40)
        .background(Color(nsColor: page.theme.primary).opacity(0.14))
        .accessibilityElement(children: .contain)
    }
}

/// The words are the approved design's (hashbrown-prep-pictures, history-*.png), except that a commit is titled
/// with its message rather than its time. Not private: the checks draw it (`--history-pictures`).
struct VersionHistoryPanel: View {
    @ObservedObject var page: PageController

    private var days: [(Date, [GitCommit])] {
        let groups = Dictionary(grouping: page.historyCommits) { Calendar.current.startOfDay(for: $0.date) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0] ?? []) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Version history").font(.title3.bold())
                Spacer()
                Button { page.toggleHistory() } label: { Label("Close Version History", systemImage: "xmark").labelStyle(.iconOnly) }
                    .buttonStyle(.plain).help("Close version history")
            }
            .padding(.bottom, 14)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Button { page.selectHistory(nil) } label: {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "pencil").accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Current: working tree").fontWeight(.semibold)
                                // What the page holds that the version it's compared with doesn't: all uncommitted
                                // when that's the last commit.
                                Text(page.comparingWithLastCommit ? HistoryText.count(page.reviewEdits.count, "uncommitted edit")
                                     : HistoryText.count(page.reviewEdits.count, "edit") + " since this version")
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color(nsColor: page.theme.primary).opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    Text("COMPARE WITH").font(.caption.bold()).kerning(0.8).foregroundStyle(.secondary).padding(.top, 8)
                        .accessibilityAddTraits(.isHeader)
                    if page.historyLoading { ProgressView("Loading history…") }
                    ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                        Text(day.0.formatted(.dateTime.month(.abbreviated).day()))
                            .font(.caption.bold()).foregroundStyle(.secondary)
                        ForEach(day.1) { commit in
                            // The version the page is compared with is checked, the last commit until another is picked.
                            let checked = page.comparisonCommit == commit
                            Button { page.selectHistory(commit) } label: {
                                HStack(alignment: .top, spacing: 10) {
                                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(Color(nsColor: page.theme.accent))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(commit.subject).fontWeight(.semibold)
                                        Text("\(commit.date.formatted(date: .omitted, time: .shortened)) · \(commit.author) · \(commit.shortHash)")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(checked ? Color(nsColor: page.theme.primary).opacity(0.14) : Color.clear,
                                            in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(commit.subject), \(commit.date.formatted(date: .abbreviated, time: .shortened)), \(commit.author), \(commit.shortHash)")
                            .accessibilityAddTraits(checked ? .isSelected : [])
                        }
                    }
                }
            }
            Divider().padding(.vertical, 12)
            if page.reviewEdits.indices.contains(page.selectedReviewEdit) {
                let edit = page.reviewEdits[page.selectedReviewEdit]
                Text("EDIT \(page.selectedReviewEdit + 1) OF \(page.reviewEdits.count)")
                    .font(.caption.bold()).foregroundStyle(.secondary)
                let shown = edit.shown
                Text(page.editTitle(edit)).font(.headline).padding(.top, 4)
                // Words side by side; Markdown lines (a table row, a link with its address) one above the other.
                let layout = shown.source ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 6))
                layout {
                    if !shown.before.isEmpty {
                        Text(shown.before).strikethrough().foregroundStyle(Color(nsColor: page.theme.calloutColor(.caution)))
                    }
                    if !shown.before.isEmpty, !shown.after.isEmpty, !shown.source { Image(systemName: "arrow.right").accessibilityHidden(true) }
                    if !shown.after.isEmpty {
                        Text(shown.after).foregroundStyle(Color(nsColor: page.theme.calloutColor(.tip)))
                    }
                }
                .font(shown.source ? .callout.monospaced() : .callout).lineLimit(3).padding(.top, 6)
                // Struck through isn't read out, so the words say which side is which (the arrow was read as "Right").
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(shown.before.isEmpty ? "Added: \(shown.after)"
                                    : shown.after.isEmpty ? "Removed: \(shown.before)" : "\(shown.before), changed to \(shown.after)")
                Text(page.comparingWithLastCommit
                     ? "Uncommitted · compared with \(page.comparisonCommit?.shortHash ?? "the last commit")"
                     : "Compared with \(page.comparisonCommit?.shortHash ?? "") · \(page.comparisonCommit?.date.formatted(date: .abbreviated, time: .shortened) ?? "")")
                    .font(.caption).foregroundStyle(.secondary).padding(.top, 4)
            }
            Spacer(minLength: 12)
            Text("Viewing history does not change the file.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .background(Color(nsColor: page.theme.paper))
    }
}

private struct DocumentChrome: ViewModifier {
    @ObservedObject var page: PageController
    let tabs: WindowTabs
    @Binding var document: HashbrownDocument
    var fileURL: URL?
    /// The sheet about the supporter's spot, which the spot's own button opens too.
    @Binding var aboutSpot: Bool
    @ObservedObject private var app = AppState.shared

    func body(content: Content) -> some View {
        content
            .navigationTitle(fileURL?.lastPathComponent ?? "Untitled")
            .onAppear(perform: appear)
            // Saved under another name, or another file picked for this tab (`SidebarOpen.show`).
            .onChange(of: fileURL) { _, _ in
                wire()
                page.lossy = document.lossy
                let picked = fileURL.map { SidebarOpen.picked.remove($0) != nil } ?? false
                page.load(text: document.text, filename: fileURL?.lastPathComponent, url: fileURL, carryingOptions: !picked)
                // A file picked for this tab opens for reading, as a file does (a blank new tab was for writing),
                // and at its top: the page kept the place the file before was scrolled to. One with nothing in it
                // yet (the sidebar's New File…) is for writing.
                if let fileURL, picked {
                    // The mark is read first, so it is used up for an empty file too: left there, the file came
                    // back in Edit after it was written, saved, closed and picked again.
                    let wantsEdit = SidebarOpen.consumeOpenInEdit(fileURL) || document.text.isEmpty
                    page.setEditing(wantsEdit)
                    page.textView?.scroll(.zero)
                    if wantsEdit { DispatchQueue.main.async { page.textView?.window?.makeFirstResponder(page.textView) } }
                }
                if let fileURL {
                    ReadRecord.mark(fileURL)
                    FromAgents.shared.seen(fileURL, text: document.text)
                    AgentChats.shared.load(fileURL)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { scrollToPendingAnchor() }
            }
            // From the setting, not from the window's look, which now follows the theme (see `preferredColorScheme`).
            .onChange(of: app.showsDark) { _, new in page.setTheme(dark: new) }
            .onChange(of: app.theme(dark: app.showsDark)) { _, _ in page.setTheme(dark: app.showsDark) }
            .onChange(of: app.spaceBelow) { _, _ in page.rebuild(keepUndo: true) }
            .onChange(of: app.typography) { _, _ in page.rebuild(keepUndo: true) }
            .onChange(of: app.remoteImages) { _, _ in page.rebuild(keepUndo: true) }
            .sheet(isPresented: $aboutSpot) { SupporterSheet().tint(Color(nsColor: page.theme.accent)) }
            // The Hashbrown menu's item opens the same sheet, in the front window.
            .focusedSceneValue(\.aboutSpot, { aboutSpot = true })
            .sheet(item: $page.linkReport, onDismiss: page.linkReportClosed) { report in
                LinkReportSheet(page: page, report: report).tint(Color(nsColor: page.theme.accent))
            }
            .onReceive(NotificationCenter.default.publisher(for: Anchors.arrived)) { _ in scrollToPendingAnchor() }
            // A commit may have been made while Hashbrown was in the background.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in page.refreshHead() }
            // Reverting to an earlier version hands the window a new document.
            .onChange(of: ObjectIdentifier(document.contents)) { _, _ in
                wire()
                page.load(text: document.text, filename: fileURL?.lastPathComponent, url: fileURL)
            }
            .background(WindowTabbing())
            .background(FileWatch(url: fileURL, text: document.text, page: page) { text in
                let previous = document.text
                // Not a write to the document: see DocumentContents.
                document.contents.reloaded(text)
                page.load(text: text, filename: fileURL?.lastPathComponent, url: fileURL)
                page.reloadedFromDisk(previous: previous)
                if let fileURL {
                    ReadRecord.mark(fileURL)
                    FromAgents.shared.seen(fileURL, text: text)
                }
                // The window matches the file as it is now, so the next save isn't taken for a conflict with
                // whoever changed it.
                if let saved = page.windowDocument, let date = (try? fileURL?.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                    saved.fileModificationDate = date
                }
            })
    }

    /// Edits on the page go to this window's document.
    private func wire() {
        let contents = document.contents
        page.onCommit = { contents.edited($0) }
    }

    private func appear() {
        // A file is open: the start page has done its job.
        if fileURL != nil { StartWindow.close() }
        wire()
        page.setTheme(dark: app.showsDark)
        page.lossy = document.lossy
        page.load(text: document.text, filename: fileURL?.lastPathComponent, url: fileURL)
        // An empty page or a file just made from a template is for writing. Other files, and the welcome page,
        // open for reading.
        // The mark first, so an empty file uses it up as well.
        let wantsEdit = fileURL.map(SidebarOpen.consumeOpenInEdit) == true || document.text.isEmpty
        if wantsEdit {
            page.setEditing(true)
            // Once the page is in its window: with the sidebar open, the window gave the keyboard to its search
            // field (seen on macOS 27: a new tab's first words went there).
            DispatchQueue.main.async { page.textView?.window?.makeFirstResponder(page.textView) }
        }
        // The page is laid out a moment after it appears.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { scrollToPendingAnchor() }
    }

    /// A link, `hashbrown://open` or Search in Files named a section or a line of this file. A closed tab's page can
    /// still be in memory: the place is for the one that's open.
    private func scrollToPendingAnchor() {
        guard !tabs.closed, tabs.window != nil, let url = fileURL?.standardizedFileURL, let anchor = Anchors.pending.removeValue(forKey: url) else { return }
        switch anchor {
        case .heading(let heading): page.scrollToHeading(heading)
        case .line(let line): page.scrollToLine(line)
        case .link(let link): page.reveal(link)
        }
    }
}

/// View › Theme: the page's appearance, the themes chosen last (each with its paint), and All Themes…, which
/// opens Settings › Appearance. It listed every theme before: 84 items.
struct ThemeMenu: View {
    @ObservedObject private var app = AppState.shared

    var body: some View {
        ForEach(AppState.Appearance.allCases) { appearance in
            Toggle(appearance.title, isOn: Binding(get: { app.appearance == appearance }, set: { if $0 { app.appearance = appearance } }))
        }
        Divider()
        Section("Recent") {
            ForEach(app.recentThemes.compactMap(app.pair)) { pair in
                Toggle(isOn: Binding(get: { app.theme(dark: dark).id == pair.id }, set: { _ in PaintBox.choose(pair, forDark: dark) })) {
                    Label { Text(pair.name) } icon: { Image(nsImage: Self.paint(pair)) }
                }
            }
        }
        Divider()
        Menu("Custom Themes") { CustomThemeMenu(forDark: dark) }
        Button("All Themes…") { Self.openAll() }
    }

    /// The page a pick goes to: the one the front window shows.
    private var dark: Bool { app.showsDark }

    static func paint(_ pair: ThemePair) -> NSImage {
        ImageRenderer(content: PaintDot(pair: pair, size: 14).padding(-3.5)).nsImage ?? NSImage()
    }

    static func openAll() {
        AppState.shared.settingsTab = .appearance
        SettingsView.open()
    }
}

struct AboutSpotKey: FocusedValueKey { typealias Value = () -> Void }

extension FocusedValues {
    /// Opens the sheet about the spot in the front window.
    var aboutSpot: (() -> Void)? {
        get { self[AboutSpotKey.self] }
        set { self[AboutSpotKey.self] = newValue }
    }
}

/// Who has the spot in the middle of the toolbar: "Supported by" and their name. Someone pays for the
/// spot for a set time, and everyone sees the same one; nothing is picked for the person looking. Nobody
/// has it yet, so there's none: when a supporter signs, fill in `current` (a real logo can replace the
/// symbol), and the spot shows once `AppState.supporterReady` is on too.
struct Supporter {
    let name: String
    let tagline: String
    let symbol: String
    let url: URL

    static let current: Supporter? = nil
}

/// A soft wash of the theme's colours, from its primary through its second colour to its highlight, for
/// the toolbar, the tab row and the bars under them, which are drawn plain over it.
struct ThemeWash: View {
    let theme: HBTheme

    var body: some View {
        LinearGradient(stops: BarWash.stops(theme).map { .init(color: Color(nsColor: $0.color), location: $0.at) },
                       startPoint: .leading, endPoint: .trailing)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The button about the spot, as an AppKit button. In the system's toolbar, where the spot was, a second
/// SwiftUI control in a toolbar item was read out with the first one's name in every window after the first
/// (seen on macOS 26.5 and 27.3: this button as "Supported by" and the supporter's name); an AppKit button's
/// name is its own.
private struct InfoButton: NSViewRepresentable {
    var action: () -> Void

    func makeNSView(context: Context) -> NSButton {
        let image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil) ?? NSImage()
        let button = NSButton(image: image, target: context.coordinator, action: #selector(Coordinator.pressed))
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = "About this spot: what it is, and how to hide it for good"
        button.setAccessibilityLabel("About this spot")
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) { context.coordinator.action = action }
    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    final class Coordinator: NSObject {
        var action: () -> Void
        init(action: @escaping () -> Void) { self.action = action }
        @objc func pressed() { action() }
    }
}

/// The supporter's spot: "Supported by", their logo and name, as one link to their site, and beside it in
/// the same capsule the button that opens the one sheet about the spot. The capsule is the one coloured
/// one in the bar: the theme's primary over a flat veil, with a rim of it.
struct SupporterPill: View {
    let supporter: Supporter
    var theme: HBTheme
    /// Without the tagline, for windows too narrow for it.
    var compact = false
    /// Opens the sheet about the spot.
    var onAbout: () -> Void
    @Environment(\.openURL) private var openURL
    /// The pointer is over the link: the name is underlined, as a link is, so it's seen to be one.
    @State private var hovering = false
    /// The height of the system's toolbar capsules, so the spot sits level with them.
    private let pillHeight: CGFloat = 36

    var body: some View {
        HStack(spacing: 0) {
            Button { openURL(supporter.url) } label: {
                HStack(spacing: 7) {
                    // The small words a step stronger than the system's secondary label, to read as well on
                    // the tinted capsule as on the plain bar (BarWash.smallWords).
                    Text("Supported by")
                        .font(.system(size: 11))
                        .foregroundStyle(.primary.opacity(BarWash.smallWords(theme)))
                    // The placeholder's symbol, in the theme's colour. A supporter's own logo keeps its colours.
                    Image(systemName: supporter.symbol)
                        .font(.system(size: 18))
                        .foregroundStyle(Color(nsColor: theme.primary))
                        .accessibilityHidden(true)
                    Text(supporter.name).fontWeight(.semibold).underline(hovering).foregroundStyle(.primary.opacity(BarWash.name(theme)))
                    if !compact { Text(supporter.tagline).foregroundStyle(.primary.opacity(BarWash.smallWords(theme))) }
                }
                .font(.system(size: 13))
                .lineLimit(1)
                // Its natural width: the toolbar would otherwise squeeze the name and tagline to "Your… Reac…".
                .fixedSize()
                .padding(.leading, 14)
                .padding(.trailing, 10)
                .frame(height: pillHeight)
                // All of it is the link: the words, the logo and the space between them.
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { over in
                guard over != hovering else { return }
                hovering = over
                if over { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
            .help("Open \(supporter.name)’s site")
            .accessibilityLabel("Supported by \(supporter.name). \(supporter.tagline)")
            .accessibilityHint("Opens their site")
            .accessibilityAddTraits(.isLink)
            Divider().frame(height: 18)
            InfoButton(action: onAbout)
                .frame(width: 34, height: pillHeight)
                .padding(.trailing, 4)
        }
        // Flat: the bar's wash, a veil over it, the primary's tint, and a rim. `BarWash.spotGlass` is this, flattened.
        .background(Capsule().fill(Color(nsColor: theme.primary).opacity(BarWash.spotTint(theme))))
        .background(Capsule().fill(Color(nsColor: BarWash.veil(theme))))
        .overlay(Capsule().strokeBorder(Color(nsColor: theme.primary).opacity(BarWash.spotRim(theme))).allowsHitTesting(false))
    }
}

/// A sheet's main button in the theme: its primary, with its ink. The system's prominent button is the Mac's
/// accent colour, and grey while the window isn't the key one.
struct FilledButton: ButtonStyle {
    let theme: HBTheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color(nsColor: theme.accentInk))
            .padding(.horizontal, 20)
            .frame(height: 30)
            .background(Capsule().fill(Color(nsColor: theme.primary).opacity(configuration.isPressed ? 0.8 : 1)))
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Capsule())
    }
}

/// What floats over the page (the find bar, the word count) sits on: a material and a thin rim. No glass: the
/// owner never cared for it (2026-12-08).
struct PillSurface<S: InsettableShape>: ViewModifier {
    let shape: S

    func body(content: Content) -> some View {
        content
            .background(shape.fill(.regularMaterial))
            // Inside the shape: a line drawn half outside it is cut off where the view ends.
            .overlay(shape.strokeBorder(Color.primary.opacity(0.12)).allowsHitTesting(false))
    }
}

/// "Updated just now · 3 changes", for a while after another app rewrote the file: a click goes to the first
/// change, and the margin marks show them all. (The window reloaded it without a sign before.)
private struct ReloadPill: View {
    @ObservedObject var page: PageController

    var body: some View {
        if let count = page.reloadNotice {
            Button {
                page.reloadNotice = nil
                _ = page.jumpToChange(1)
            } label: {
                Label(count == 0 ? "Updated just now" : "Updated just now · \(count) change\(count == 1 ? "" : "s")",
                      systemImage: "arrow.triangle.2.circlepath")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color(nsColor: page.theme.accent).opacity(0.5)))
            }
            .buttonStyle(.plain)
            .help(page.changeCount > 0 ? "Go to the first change" : "Another app changed this file")
            .transition(.opacity)
            // It goes by itself after a while; each new rewrite starts the while again.
            .task(id: count) {
                try? await Task.sleep(for: .seconds(12))
                if !Task.isCancelled { page.reloadNotice = nil }
            }
        }
    }
}

/// Not private: the checks draw it.
struct FindBar: View {
    @ObservedObject var page: PageController
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Find", text: $page.query)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { page.nextHit(1) }
                .onChange(of: page.query) { _, _ in page.refreshFind() }
                .onExitCommand { page.closeFind() }
            if !page.query.isEmpty {
                Text(page.findCount == 0 ? "No matches" : "\(page.findPosition + 1) of \(page.findCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Button { page.nextHit(-1) } label: { Label("Previous Match", systemImage: "chevron.up") }
                .help("Previous match (⇧⌘G)")
                .disabled(page.findCount == 0)
            Button { page.nextHit(1) } label: { Label("Next Match", systemImage: "chevron.down") }
                .help("Next match (⌘G)")
                .disabled(page.findCount == 0)
            Toggle(isOn: $page.findOptions.matchCase) { Text("Aa") }
                .toggleStyle(.button)
                .help("Match Case")
                .accessibilityLabel("Match Case")
            Toggle(isOn: $page.findOptions.wholeWords) { Text("W").underline() }
                .toggleStyle(.button)
                .help("Whole Words")
                .accessibilityLabel("Whole Words")
            Button { page.closeFind() } label: { Label("Close Find", systemImage: "xmark") }
                .help("Close (Esc)")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .foregroundStyle(Color(nsColor: page.theme.ink))
        // While editing: what to put in a match's place. Matches in tables, callouts and diagrams are left to them.
        .safeAreaInset(edge: .bottom, spacing: 6) {
            if page.editing {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.2.squarepath")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Replace", text: $page.replacement)
                        .textFieldStyle(.plain)
                        .onSubmit { page.replaceCurrent() }
                    Button("Replace") { page.replaceCurrent() }
                        .disabled(page.findCount == 0)
                        .help("Replace this match and go to the next")
                    Button("All") { page.replaceAll() }
                        .disabled(page.findCount == 0)
                        .help("Replace every match in the page's text")
                        .accessibilityLabel("Replace All")
                }
                .buttonStyle(.borderless)
            }
        }
        // The page holds first responder as the bar appears; taking focus a turn later lets it hand over.
        .onAppear { DispatchQueue.main.async { focused = true } }
        .onChange(of: page.findFocusRequests) { _, _ in DispatchQueue.main.async { focused = true } }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        // The bar's surface, with a rim of the theme's focus colour.
        .modifier(PillSurface(shape: RoundedRectangle(cornerRadius: 17, style: .continuous)))
        .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).strokeBorder(Color(nsColor: page.theme.focus).opacity(0.7)))
        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
        .frame(width: 380)
        .tint(Color(nsColor: page.theme.accent))
    }
}

struct JSONBar: View {
    @ObservedObject var page: PageController

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").accessibilityHidden(true)
            // The search takes what room there is; the rest keeps its size. Four text buttons wanted 700 points, and
            // "Previous" broke mid-word in a narrow window.
            TextField("Find JSON key or path", text: $page.jsonKeyQuery)
                .textFieldStyle(.plain)
                .frame(minWidth: 60, idealWidth: 140, maxWidth: .infinity)
                .onSubmit { page.jumpToJSONField() }
            Text("\(page.jsonMatches.count) fields")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .fixedSize()
            Button { page.jumpToJSONField(-1) } label: { Label("Previous JSON Field", systemImage: "chevron.up") }
                .labelStyle(.iconOnly)
                .help("Previous JSON Field")
                .disabled(page.jsonMatches.isEmpty)
            Button { page.jumpToJSONField() } label: { Label("Next JSON Field", systemImage: "chevron.down") }
                .labelStyle(.iconOnly)
                .help("Next JSON Field")
                .disabled(page.jsonMatches.isEmpty)
            Menu("Copy") {
                Button("Copy JSON Pointer") { page.copyJSONField(pointer: true) }
                Button("Copy Value") { page.copyJSONField(pointer: false) }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Copy the field's JSON Pointer or its value")
            .disabled(page.selectedJSONField == nil)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.1)))
    }
}

/// Over a JSON file that doesn't parse: where, and why, as the parser says. The file is shown as written.
struct JSONProblemBanner: View {
    let problem: JSONProblem
    let show: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text("Not valid JSON at line \(problem.line), column \(problem.column): \(problem.message). It's shown as written.")
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Show") { show() }
                .help("Put the caret where the JSON stops parsing")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// Shown under the toolbar while editing. It sits in its own row, so it never covers the text being edited.
/// Four groups of plain icons with a thin line between them: the block's style, text, lists, insert.
struct EditBar: View {
    @ObservedObject var page: PageController

    var body: some View {
        HStack(spacing: 8) {
            group {
                // What the caret's block is, and what it can become.
                Menu {
                    Button("Paragraph") { page.setHeading(0) }
                    ForEach(1...4, id: \.self) { level in
                        Button("Heading \(level)") { page.setHeading(level) }
                    }
                    Divider()
                    Button("Quote") { page.setStyle(.quote) }
                    Button("Code Block") { page.setStyle(.code) }
                } label: {
                    Text(page.format.styleTitle)
                        .frame(minWidth: 86, alignment: .leading)
                }
                // A cell isn't a block the menu can change; the page's caret is in another one.
                .disabled(page.format.inTable)
                .menuStyle(.borderlessButton)
                // The page's ink, not its accent: in the accent the menu's words read as a link.
                .tint(.primary)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(height: 26)
                .help("Paragraph, heading, quote or code for this block (⌥⌘0–4). Or type # and a space.")
                .accessibilityLabel("Block style")
                .accessibilityValue(page.format.style?.title ?? "Mixed")
            }
            line
            group {
                style("Bold", "⌘B", "bold", page.format.bold) { page.toggleTrait(.boldFontMask) }
                style("Italic", "⌘I", "italic", page.format.italic) { page.toggleTrait(.italicFontMask) }
                style("Strikethrough", "⇧⌘X", "strikethrough", page.format.strike) { page.toggleStrike() }
                style("Code", "⇧⌘C", "chevron.left.forwardslash.chevron.right", page.format.code) { page.toggleCode() }
                button("Link", "⌘K", "link", false) { page.makeLink() }
            }
            line
            group {
                button("Bulleted List", "⇧⌘8", "list.bullet", page.format.style == .bullets) { page.setStyle(.bullets) }
                button("Numbered List", "⇧⌘7", "list.number", page.format.style == .numbers) { page.setStyle(.numbers) }
                button("Task List", "⇧⌘9", "checklist", page.format.style == .tasks) { page.setStyle(.tasks) }
            }
            line
            group {
                Menu {
                    InsertMenu(page: page)
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 30, height: 26)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .tint(.primary)
                // As big as the buttons beside it: the menu would shrink to its plus sign.
                .frame(width: 30, height: 26)
                .help("Insert a picture, table, code block, diagram, formula, divider, callout or HTML. Or type / on an empty line.")
                .accessibilityLabel("Insert")
            }
        }
    }

    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 2) { content() }
    }

    private var line: some View { Divider().frame(height: 18) }

    /// Bold and the like change the selected text, so they wait for a selection.
    private func style(_ name: String, _ shortcut: String, _ symbol: String, _ on: Bool, action: @escaping () -> Void) -> some View {
        button(name, shortcut, symbol, on, action: action)
            .disabled(!page.format.hasSelection)
            .opacity(page.format.hasSelection ? 1 : 0.4)
            .help(page.format.hasSelection ? "\(name) (\(shortcut))" : "\(name) (\(shortcut)). Select some text first.")
    }

    private func button(_ name: String, _ shortcut: String, _ symbol: String, _ on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 30, height: 26)
                .background(on ? Color.accentColor.opacity(0.25) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(name) (\(shortcut))")
        .accessibilityLabel(name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The blocks the page can add, for the edit bar and the Insert menu.
struct InsertMenu: View {
    var page: PageController?

    var body: some View {
        ForEach(Insertable.blocks) { item in
            Button { page?.insert(item) } label: { Label(item.title, systemImage: item.symbol) }
                .disabled(item == .contents && page?.hasLinkableHeading != true)
        }
        Menu("Callout") {
            ForEach(Insertable.callouts) { item in
                Button { page?.insert(item) } label: { Label(item.title, systemImage: item.symbol) }
            }
        }
        Menu("HTML") {
            ForEach(Insertable.htmlBlocks) { item in
                Button { page?.insert(item) } label: { Label(item.title, systemImage: item.symbol) }
            }
        }
    }
}

/// Sections a link asked for, by file, until that file's window is there to scroll to them.
@MainActor
enum Anchors {
    static var pending: [URL: Anchor] = [:]
    static let arrived = Notification.Name("hbAnchor")
}

/// Where in a file to open it: a section, by its heading's anchor, a line of the file, counting from 1, or a link
/// Check Links found there.
enum Anchor: Equatable {
    case heading(String)
    case line(Int)
    case link(DocumentLink)
}

/// What Check Links found: each link that leads nowhere, and why. Clicking one shows it on the page.
private struct LinkReportSheet: View {
    let page: PageController
    let report: LinkReport
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.bold())
            Text(detail)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !report.issues.isEmpty {
                List(Array(report.issues.enumerated()), id: \.offset) { _, issue in
                    Button {
                        page.show(issue.link)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            if let source = issue.link.source {
                                Text(source.path)
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                            }
                            Text(issue.link.text.isEmpty ? issue.link.target : issue.link.text).fontWeight(.medium)
                            Text(issue.link.target).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            Text(issue.problem).font(.caption).foregroundStyle(.red)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(issue.link.source == nil ? "Show this link on the page" : "Open the note containing this link")
                }
                .frame(minHeight: 120, maxHeight: 280)
            }
            HStack {
                if report.checkingFiles {
                    ProgressView().controlSize(.small)
                } else if report.checkingWeb {
                    ProgressView().controlSize(.small)
                    Text("Asking \(report.webLinks.count) web \(report.webLinks.count == 1 ? "address" : "addresses")…").foregroundStyle(.secondary)
                }
                Spacer()
                if !report.webLinks.isEmpty, !report.checkedWeb {
                    Button("Check Web Links") { page.checkWebLinks() }
                        .disabled(report.checkingWeb)
                        .help("Asks each web address’s server whether the page is there")
                }
                Button(report.checkingFiles ? "Cancel" : "Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private var title: String {
        if report.checkingFiles { return "Checking links…" }
        if report.total == 0 { return "This page has no links" }
        if report.issues.isEmpty { return report.checkedWeb || report.webLinks.isEmpty ? "Every link works" : "Links to files and headings work" }
        return report.issues.count == 1 ? "1 link needs attention" : "\(report.issues.count) links need attention"
    }

    private var detail: String {
        if report.checkingFiles { return "Reading this page and linked Markdown files." }
        if report.total == 0 { return "Nothing to check." }
        let web = report.webLinks.count
        let local = report.total - web
        let scope = report.files == 1 ? "" : " across \(report.files) files"
        var parts = ["Checked \(local) local \(local == 1 ? "link" : "links")\(scope)."]
        if web > 0 {
            let addresses = "\(web) web \(web == 1 ? "address" : "addresses")"
            parts.append(report.checkedWeb ? "\(addresses), checked." : "\(addresses), not asked yet: checking \(web == 1 ? "it contacts its server" : "them contacts their servers").")
        }
        return parts.joined(separator: " ")
    }
}

@MainActor
private struct SourcePane: NSViewRepresentable {
    @ObservedObject private var app = AppState.shared
    @ObservedObject var page: PageController
    func makeNSView(context: Context) -> NSScrollView {
        let textView = SourceTextView()
        textView.allowsUndo = true
        textView.isRichText = false
        textView.string = page.sourceText
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.delegate = context.coordinator
        // As far down as the page's text, below the bar's wash, which the first line ran into (B8.8).
        textView.textContainerInset = NSSize(width: 12, height: 36)
        textView.setAccessibilityLabel("Markdown source")
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = textView
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? SourceTextView else { return }
        let theme = page.theme, matchingRange = page.matchingSourceRange
        let font = Typography.$preview.withValue(page.fontPreview) {
            Typography.font(13 * app.typography.size / 16, code: true)
        }
        if textView.font != font { textView.font = font }
        textView.isEditable = page.editing
        textView.backgroundColor = theme.codeBackground
        textView.textColor = theme.codeInk
        textView.insertionPointColor = theme.accent
        textView.selectedTextAttributes = [.backgroundColor: theme.selection, .foregroundColor: theme.ink]
        textView.counterpartRange = matchingRange
        textView.setAccessibilityHelp(matchingRange == nil ? nil : "Corresponding source block marked in the gutter. Click its marker to jump there.")
        var replaced = false
        if textView.string != page.sourceText {
            textView.replace(with: page.sourceText)
            replaced = true
        }
        // A new text or theme. Typing is coloured when the page catches up.
        if replaced || context.coordinator.colouredTheme != theme.id {
            context.coordinator.colouredTheme = theme.id
            textView.colourMarkdown(theme: theme)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(page: page) }
    final class Coordinator: NSObject, NSTextViewDelegate {
        let page: PageController
        var colouredTheme: String?
        init(page: PageController) { self.page = page }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? SourceTextView else { return }
            page.sourceEdited(view.string, from: view)
            page.sourceSelectionChanged(view.selectedRange())
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, view.string == page.sourceText else { return }
            page.sourceSelectionChanged(view.selectedRange())
        }
        func textDidEndEditing(_ notification: Notification) { page.finishSourceEdit() }
    }
}

/// The Markdown pane keeps its own undo history. Each edit re-renders the page, which clears the page's,
/// and the window would otherwise send ⌘Z to that.
final class SourceTextView: NSTextView {
    private let history = UndoManager()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isAutomaticSpellingCorrectionEnabled = false
        isGrammarCheckingEnabled = false
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
        isAutomaticSpellingCorrectionEnabled = false
        isGrammarCheckingEnabled = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        isAutomaticSpellingCorrectionEnabled = false
        isGrammarCheckingEnabled = false
    }
    var counterpartRange: NSRange? {
        didSet {
            guard counterpartRange != oldValue else { return }
            needsDisplay = true
            setAccessibilityCustomActions(counterpartRange == nil ? [] : [NSAccessibilityCustomAction(name: "Jump to corresponding source block") { [weak self] in
                MainActor.assumeIsolated { self?.jumpToCounterpart() ?? false }
            }])
        }
    }
    override var undoManager: UndoManager? { history }
    @objc func undo(_ sender: Any?) { if isEditable { history.undo() } }
    @objc func redo(_ sender: Any?) { if isEditable { history.redo() } }

    /// New text from the page. The history's ranges belong to the old text, so it goes with it.
    func replace(with text: String) {
        string = text
        history.removeAllActions()
    }

    private var markerRect: NSRect? {
        guard let counterpartRange, counterpartRange.length > 0, let layoutManager, let textContainer,
              NSMaxRange(counterpartRange) <= (textStorage?.length ?? 0) else { return nil }
        let glyphs = layoutManager.glyphRange(forCharacterRange: counterpartRange, actualCharacterRange: nil)
        let box = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
        return NSRect(x: 3, y: box.minY + textContainerOrigin.y, width: 3, height: box.height)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let markerRect else { return }
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: markerRect, xRadius: 1.5, yRadius: 1.5).fill()
    }

    override func mouseDown(with event: NSEvent) {
        if let markerRect,
           markerRect.insetBy(dx: -4, dy: -2).contains(convert(event.locationInWindow, from: nil)) {
            jumpToCounterpart()
            return
        }
        super.mouseDown(with: event)
    }

    @discardableResult
    func jumpToCounterpart() -> Bool {
        guard let counterpartRange, NSMaxRange(counterpartRange) <= (textStorage?.length ?? 0) else { return false }
        window?.makeFirstResponder(self)
        setSelectedRange(NSRange(location: counterpartRange.location, length: 0))
        scrollRangeToVisible(counterpartRange)
        return true
    }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if let action = item.action,
           action == #selector(toggleAutomaticSpellingCorrection(_:))
           || action == #selector(toggleGrammarChecking(_:)) {
            (item as? NSMenuItem)?.state = .off
            return false
        }
        guard item.action == #selector(undo(_:)) || item.action == #selector(redo(_:)) else {
            return super.validateUserInterfaceItem(item)
        }
        let undoing = item.action == #selector(undo(_:))
        (item as? NSMenuItem)?.title = undoing ? history.undoMenuItemTitle : history.redoMenuItemTitle
        return isEditable && (undoing ? history.canUndo : history.canRedo)
    }
}

/// Reveal in Finder, and every app that can open the file, the one used last first. For File → Open With.
struct OpenWithItems: View {
    let url: URL?
    @ObservedObject private var app = AppState.shared
    var body: some View {
        if let url {
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Divider()
            let apps = NSWorkspace.shared.urlsForApplications(toOpen: url)
            ForEach(ordered(apps), id: \.self) { appURL in
                Button(appURL.deletingPathExtension().lastPathComponent) {
                    app.rememberOpenApp(appURL.path)
                    let config = NSWorkspace.OpenConfiguration()
                    NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: config)
                }
            }
        } else {
            Text("Save the file to open it elsewhere")
        }
    }

    private func ordered(_ apps: [URL]) -> [URL] {
        guard let last = app.lastOpenApp else { return apps }
        return apps.sorted { $0.path == last && $1.path != last }
    }
}

/// The one sheet about the supporter's spot: what it is, and the one-time purchase that hides it.
struct SupporterSheet: View {
    @ObservedObject private var app = AppState.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var key = ""
    @State private var keyError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("About this spot").font(.title2.bold())
            Text("Hashbrown is free, editing included, and this spot in the toolbar is what pays for it. One company takes it for a set time, and everyone sees the same one: nothing is chosen for you, nothing tracks you, and nothing looks at your files.")
                .fixedSize(horizontal: false, vertical: true)
            Text("A one-time purchase hides the spot for good, on up to three of your Macs. No subscription. Hashbrown stays free either way.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Paste the key from your receipt (HB1.…)", text: $key)
                .textFieldStyle(.roundedBorder)
            if let keyError { Text(keyError).foregroundStyle(.red).font(.caption) }
            HStack {
                Button("Not Now") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if AppState.supporterReady, let purchase = AppState.keyURL { Button("Buy a Key…") { openURL(purchase) } }
                Button("Hide the Spot") {
                    if let error = app.activate(key) { keyError = error } else { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(key.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

/// Reloads the page when another app changes the file, unless this window has edits the file doesn't.
/// Every document window tabs by one rule, whatever its kind: they share a tabbing identifier, so the Mac's tab setting
/// alone decides (Fable F34: Markdown files opened as windows, JSON and HTML as tabs of one window).
enum DocumentTabbing {
    static let identifier = "com.tommyent.hashbrown.document"
}

/// Gives its window the documents' tabbing identifier and its empty top strip as it's put in one, before the
/// window is shown.
struct WindowTabbing: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { TabbingView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class TabbingView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.tabbingIdentifier = DocumentTabbing.identifier
            // A toolbar with nothing in it: it keeps the window's top strip tall, with the window's buttons
            // centred in it, and the app's own bar (`TopBar`) is drawn there.
            if window.toolbar == nil {
                let strip = NSToolbar(identifier: "hashbrown.strip")
                // Icons only: with room for labels the strip is 66 points, and the page started 14 under the bar.
                strip.displayMode = .iconOnly
                window.toolbar = strip
                window.toolbarStyle = .unified
            }
            window.titleVisibility = .hidden
            // Clear: under the strip's own band a tab got no hover and no drag (seen on macOS 26.7).
            window.titlebarAppearsTransparent = true
        }
    }
}

@MainActor
struct FileWatch: NSViewRepresentable {
    var url: URL?
    var text: String
    var page: PageController
    var onChange: (String) -> Void
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.text = text
        context.coordinator.page = page
        context.coordinator.onChange = onChange
        context.coordinator.watch(url)
    }
    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) { coordinator.stop() }
    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Where the open file went when it was renamed or moved and nothing took its place; nil for a save that
    /// swapped a new file in. A plain `mv` isn't told to the document as Finder's rename is: the tab kept the old
    /// name, and the next keystroke saved the page there, a second copy (seen on macOS 26.7).
    static func moved(_ url: URL, fd: Int32) -> URL? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(fd, F_GETPATH, &buffer) == 0 else { return nil }
        let path = String(cString: buffer)
        let fm = FileManager.default
        guard path != url.path, fm.fileExists(atPath: path), !fm.fileExists(atPath: url.path) else { return nil }
        return URL(fileURLWithPath: path)
    }

    @MainActor
    final class Coordinator {
        private var source: DispatchSourceFileSystemObject?
        private var url: URL?
        /// Bumped by every start and stop, so a retry scheduled before either does nothing.
        private var generation = 0
        private var writeSequence = 0
        var text = ""
        weak var page: PageController?
        var onChange: (String) -> Void = { _ in }

        func watch(_ url: URL?) {
            guard url != self.url else { return }
            self.url = url
            start()
        }

        private func start(attempt: Int = 0) {
            stop()
            guard let url else { return }
            let token = generation
            let fd = open(url.path, O_EVTONLY)
            guard fd >= 0 else {
                // Mid-save, the file can be gone for a moment. Look again for a while, then give up:
                // a real move or rename reaches `watch` with the new URL.
                if attempt < 20 { later(0.5, token) { $0.start(attempt: attempt + 1); $0.reload() } }
                return
            }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename], queue: .main)
            source.setEventHandler { [weak self, weak source] in
                guard let events = source?.data else { return }
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if events.isDisjoint(with: [.delete, .rename]) {
                        // An in-place writer can truncate the old tail just after writing the new bytes.
                        self.writeSequence += 1
                        let sequence = self.writeSequence
                        self.later(0.1, token) { if $0.writeSequence == sequence { $0.reload() } }
                    } else {
                        self.later(0.2, token) {
                            // Still this watch, so `fd` is open.
                            if let moved = FileWatch.moved(url, fd: fd), let document = $0.page?.windowDocument,
                               document.fileURL?.path == url.path {
                                document.fileURL = moved
                                $0.watch(moved)
                            } else {
                                // Most apps save by swapping in a new file, which ends this watch. Watch the new one.
                                $0.start(); $0.reload()
                            }
                        }
                    }
                }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            self.source = source
        }

        private func later(_ delay: Double, _ token: Int, _ work: @escaping (Coordinator) -> Void) {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.generation == token else { return }
                    work(self)
                }
            }
        }

        func stop() {
            generation += 1
            source?.cancel()
            source = nil
        }

        private func reload() {
            guard let url, let data = try? Data(contentsOf: url), let disk = String(data: data, encoding: .utf8) else { return }
            // A save can finish after the last application event that refreshed the tab's edited dot.
            if disk == page?.rawText, let document = page?.windowDocument {
                if page?.fileURL == url, page?.hasCommittedEdits == true { page?.confirmedSave(disk) }
                document.performActivity(withSynchronousWaiting: false) { [weak page] done in
                    defer { done() }
                    guard let window = page?.textView?.window else { return }
                    for tab in window.tabGroup?.windows ?? [window] {
                        WindowTabs.models.object(forKey: tab)?.read()
                    }
                }
                return
            }
            guard disk != text, page?.windowDocument?.isDocumentEdited != true else { return }
            onChange(disk)
        }
    }
}

extension NSTextView {
    /// Markdown's own marks in the theme's code colours (Core's `Highlighter`), as layout-only colours: the text,
    /// its undo history and what's saved don't change. A file over a megabyte stays one colour.
    func colourMarkdown(theme: HBTheme) {
        guard let layout = layoutManager else { return }
        let text = string
        let all = NSRange(location: 0, length: (text as NSString).length)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        guard all.length < 1_000_000 else { return }
        let coloured = NSMutableAttributedString(string: text)
        PageRenderer.apply(Highlighter.highlight(text, language: "markdown"), to: coloured, text: text, theme: theme)
        coloured.enumerateAttribute(.foregroundColor, in: all) { value, range, _ in
            if let value { layout.addTemporaryAttribute(.foregroundColor, value: value, forCharacterRange: range) }
        }
    }
}
