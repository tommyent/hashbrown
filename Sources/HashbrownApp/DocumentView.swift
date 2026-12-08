import AppKit
import SwiftUI

struct DocumentView: View {
    @Binding var document: HashbrownDocument
    var fileURL: URL?
    @StateObject private var page = PageController()
    @ObservedObject private var app = AppState.shared
    @Environment(\.colorScheme) private var scheme
    @State private var width: CGFloat = 0
    @State private var workspace = Workspace()
    /// The window's folders survive a relaunch with the window. A new window starts with none.
    @SceneStorage("hbWorkspace") private var savedWorkspace = Data()
    @State private var sidebar = NavigationSplitViewVisibility.detailOnly
    @State private var sidebarQuery = ""
    @State private var outlineHeight = OutlineSplit.savedHeight()
    @State private var outlineExpanded = true
    @State private var searchRequests = 0
    @State private var savingWorkspace = false
    /// The share of the row the Markdown or Compare has beside the page.
    @State private var besideShare: CGFloat = 0.5
    /// The least room for the page and a pane beside it, each about 320 points.
    static let roomForTwoPanes: CGFloat = 640

    var body: some View {
        NavigationSplitView(columnVisibility: $sidebar) {
            DocumentSidebar(workspace: $workspace, query: $sidebarQuery, current: fileURL, searchRequests: searchRequests,
                            page: page, outlineHeight: $outlineHeight, outlineExpanded: $outlineExpanded)
                // The system's toggle moves as the sidebar opens and closes, and every window's toolbar is one
                // customizable family, so AppKit copies the move into the other windows and crashes on the duplicate.
                // The toolbar's own Sidebar item stays put.
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(min: 180, ideal: 240)
        } detail: {
            documentStack
                .overlay(alignment: .bottom) { ReloadPill(page: page).padding(.bottom, 18) }
                .overlay(alignment: .top) {
                    if let step = page.palette { PaletteHost(page: page, workspace: $workspace, start: step).id(step) }
                }
                .background(GeometryReader { geo in
                    Color.clear.onChange(of: geo.size.width, initial: true) { _, new in width = new }
                })
        }
        // Below this the spot's tagline would push the app's own controls into the overflow menu: seen at
        // 1,100 points with the zoom level showing, where the views, the theme and Share had gone there.
        .modifier(DocumentChrome(page: page, document: $document, fileURL: fileURL, scheme: scheme, compactSupporter: width < 1180, sidebar: $sidebar))
        .focusedSceneObject(page)
        .focusedSceneValue(\.workspace, $workspace)
        .focusedSceneValue(\.saveWorkspace, workspace.folders.isEmpty ? nil : { savingWorkspace = true })
        .sheet(isPresented: $savingWorkspace) {
            SaveWorkspaceSheet(workspace: workspace, theme: page.theme, saved: app.workspaces) { name in
                var current = workspace
                current.name = name
                app.saveWorkspace(current)
                workspace = current
            }
        }
        .focusedSceneValue(\.searchSidebar, {
            sidebar = .all
            searchRequests += 1
        })
        .onAppear {
            let handed = SidebarOpen.take(fileURL)
            workspace = linked(handed?.workspace ?? (try? JSONDecoder().decode(Workspace.self, from: savedWorkspace)) ?? Workspace())
            sidebarQuery = handed?.query ?? ""
            wire()
            if let fileURL { ReadRecord.mark(fileURL) }
        }
        .onChange(of: sidebarQuery) { _, _ in wire() }
        // A pane beside the page in a window too narrow for it and the sidebar too: the sidebar goes, not the page,
        // which was left a sliver (240 points of an 820-point window).
        .onChange(of: page.showSource || page.showDiff || page.showHistory) { _, beside in
            if beside, sidebar != .detailOnly, width < DocumentView.roomForTwoPanes { sidebar = .detailOnly }
        }
        .onChange(of: workspace) { old, new in
            wire()
            savedWorkspace = (try? JSONEncoder().encode(new)) ?? Data()
            if new.folders.count > old.folders.count { sidebar = .all }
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

    /// The saved copy of a named workspace, which another window may have changed. One that's been deleted comes
    /// back unnamed, so this window's folders stay but no longer save anywhere.
    private func linked(_ workspace: Workspace) -> Workspace {
        guard let name = workspace.name else { return workspace }
        if let saved = app.workspaces.first(where: { $0.name == name }) { return saved }
        var unlinked = workspace
        unlinked.name = nil
        return unlinked
    }

    /// What the page needs from its window: the sidebar's folders, for links to files in them, and a way to
    /// open the file a link points at, in this tab or a new one, as a click in the sidebar does.
    private func wire() {
        page.workspaceFolders = workspace.folders
        let (workspace, query) = (workspace, sidebarQuery)
        page.openFile = { [weak page] url, anchor, newTab in
            if let anchor { Anchors.pending[url.standardizedFileURL] = anchor }
            SidebarOpen.open(url, from: page?.textView?.window, workspace: workspace, query: query, newTab: newTab)
            NotificationCenter.default.post(name: Anchors.arrived, object: nil)
        }
    }

    private var documentStack: some View {
        VStack(spacing: 0) {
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
                                        SourcePane(text: $page.sourceText, editable: page.editing, theme: page.theme,
                                                   matchingRange: page.matchingSourceRange, onEdit: { page.sourceEdited($0) },
                                                   onSelection: { page.sourceSelectionChanged($0) })
                                    } else {
                                        ComparePane(page: page)
                                    }
                                }
                                .frame(width: pane)
                                PaneDivider(width: pane, theme: page.theme) { besideShare = $0 / max(1, room) }
                                    .frame(width: PaneDivider.thickness)
                            }
                            HSplitView {
                                pageView.frame(minWidth: page.showHistory && page.kind == .markdown ? 360 : nil)
                                if page.showHistory, page.kind == .markdown {
                                    VersionHistoryPanel(page: page).frame(minWidth: 260, idealWidth: 300, maxWidth: 380)
                                }
                            }
                        }
                    }
                    // Half each whenever a pane opens, wherever the divider was dragged to before.
                    .onChange(of: [page.showSource, page.showDiff]) { _, _ in besideShare = 0.5 }
                }
            }
            .overlay(alignment: .top) { ThemeWash(theme: page.theme, fading: true) }
            .overlay(alignment: .top) {
                if page.scrolled {
                    LinearGradient(colors: [.black.opacity(page.theme.isDark ? 0.35 : 0.08), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 18)
                        .allowsHitTesting(false)
                }
            }
        }
        // The theme's colours behind the toolbar's glass, and behind the formatting and find bars under it.
        // (The page covers the rest of it.)
        .background(alignment: .top) { ThemeWash(theme: page.theme).ignoresSafeArea(edges: .top) }
        .background(Color(nsColor: page.theme.paper))
        // Without the toolbar's own plain band, which covered the page's colour while the formatting bar showed.
        .toolbarBackground(.hidden, for: .windowToolbar)
        // Never nil: see AppState.macIsDark.
        .preferredColorScheme(app.appearance == .dark || (app.appearance == .system && app.macIsDark) ? .dark : .light)
        .tint(Color(nsColor: page.theme.accent))
    }

    /// How wide the pane beside the page is in `room` (the row without the divider): its share, never under 240
    /// points, and leaving the page 240 (with the history beside it, the 620 the two need).
    private func besideWidth(in room: CGFloat) -> CGFloat {
        max(240, min(besideShare * room, room - (page.showHistory ? 620 : 240))).rounded()
    }

    private var pageView: some View {
        PageRepresentable(page: page)
            .overlay(alignment: .topTrailing) { findBar }
            .overlay(alignment: .bottomTrailing) { WordCountOverlay(page: page) }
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

/// The line between the pane beside the page and the page, in a strip of its own that moves it: no text view has
/// the pointer while it's on the strip, and a drag keeps the resize cursor until the button is let go.
struct PaneDivider: NSViewRepresentable {
    static let thickness: CGFloat = 7
    /// The pane's width as it's drawn, which a drag starts from.
    let width: CGFloat
    let theme: HBTheme
    let resize: (CGFloat) -> Void

    func makeNSView(context: Context) -> PaneDividerView { PaneDividerView() }

    func updateNSView(_ view: PaneDividerView, context: Context) {
        view.width = width
        view.theme = theme
        view.resize = resize
        view.needsDisplay = true
    }
}

final class PaneDividerView: NSView {
    var width: CGFloat = 0
    var theme = HBTheme.paper
    var resize: ((CGFloat) -> Void)?
    private var dragOrigin: CGFloat?
    private var dragWidth: CGFloat = 0

    /// The pane's colour up to the line and the page's after it, so the strip reads as the edges of the two.
    override func draw(_ dirtyRect: NSRect) {
        let line = (bounds.midX - 0.5).rounded()
        theme.codeBackground.setFill()
        NSRect(x: 0, y: 0, width: line, height: bounds.height).fill()
        theme.paper.setFill()
        NSRect(x: line, y: 0, width: bounds.width - line, height: bounds.height).fill()
        theme.rule.setFill()
        NSRect(x: line, y: 0, width: 1, height: bounds.height).fill()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    // In the window's coordinates: this view moves as the pane grows (see `OutlineResizeView`). The views that
    // change size under a drag would each put their own cursor back, so the window's cursor rects are off for it.
    override func mouseDown(with event: NSEvent) {
        dragOrigin = event.locationInWindow.x
        dragWidth = width
        window?.disableCursorRects()
        NSCursor.resizeLeftRight.set()
    }
    override func mouseDragged(with event: NSEvent) {
        guard let dragOrigin else { return }
        resize?(dragWidth + event.locationInWindow.x - dragOrigin)
    }
    override func mouseUp(with event: NSEvent) {
        dragOrigin = nil
        window?.enableCursorRects()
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
                .padding(.top, BarWash.fade)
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
            Text("Compared with \(page.comparisonCommit?.shortHash ?? "last commit")")
            if let date = page.comparisonCommit?.date {
                Text("· \(date.formatted(date: .abbreviated, time: .shortened))")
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
    @Binding var document: HashbrownDocument
    var fileURL: URL?
    var scheme: ColorScheme
    var compactSupporter: Bool
    @Binding var sidebar: NavigationSplitViewVisibility
    @ObservedObject private var app = AppState.shared
    @State private var aboutSpot = false

    func body(content: Content) -> some View {
        content
            .toolbar(id: SpotGuard.toolbar) { toolbar }
            .navigationTitle(fileURL?.lastPathComponent ?? "Untitled")
            .onAppear(perform: appear)
            .onChange(of: fileURL) { _, _ in
                page.lossy = document.lossy
                page.load(text: document.text, filename: fileURL?.lastPathComponent, url: fileURL)
            }
            .onChange(of: scheme) { _, new in page.setTheme(dark: new == .dark) }
            .onChange(of: [app.lightTheme, app.darkTheme]) { _, _ in page.setTheme(dark: scheme == .dark) }
            .onChange(of: app.spaceBelow) { _, _ in page.rebuild(keepUndo: true) }
            .onChange(of: app.remoteImages) { _, _ in page.rebuild(keepUndo: true) }
            .sheet(isPresented: $aboutSpot) { SupporterSheet().tint(Color(nsColor: page.theme.accent)) }
            // The Hashbrown menu's item opens the same sheet, in the front window.
            .focusedSceneValue(\.aboutSpot, { aboutSpot = true })
            .sheet(isPresented: Binding(get: { page.linkReport != nil }, set: { if !$0 { page.linkReport = nil } })) {
                LinkReportSheet(page: page).tint(Color(nsColor: page.theme.accent))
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
                if let fileURL { ReadRecord.mark(fileURL) }
                // The window matches the file as it is now, so the next save isn't taken for a conflict with
                // whoever changed it.
                if let saved = page.windowDocument, let date = (try? fileURL?.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
                    saved.fileModificationDate = date
                }
            })
    }

    @ToolbarContentBuilder
    private var toolbar: some CustomizableToolbarContent {
        items.ownCapsules()
    }

    @ToolbarContentBuilder
    private var items: some CustomizableToolbarContent {
        item("sidebar", placement: .navigation) {
            Button { sidebar = sidebar == .detailOnly ? .all : .detailOnly } label: {
                Label("Sidebar", systemImage: "sidebar.leading")
            }
            .help("Show or hide this window’s folders (⌃⌘S)")
        }
        if AppState.supporterReady { supporterItem }
        pageControls
        windowControls
    }

    /// A toolbar item that draws its own capsule (see `ownCapsules`).
    private func item<V: View>(_ id: String, placement: ToolbarItemPlacement = .primaryAction, @ViewBuilder _ content: () -> V) -> ToolbarItem<String, some View> {
        ToolbarItem(id: id, placement: placement) { content().modifier(ItemCapsule()) }
    }

    /// Icons only: the zoom button, one gap, and the pill of Edit, Beside the Page and Changes. Share and
    /// Theme are in the File and View menus. Each item draws its own capsule (`ItemCapsule`).
    @ToolbarContentBuilder
    private var pageControls: some CustomizableToolbarContent {
        item("zoom") { ZoomButton(page: page) }
        gap
        viewsItem
    }

    @ToolbarContentBuilder
    private var windowControls: some CustomizableToolbarContent {
        // Open With is in the File menu. Customize Toolbar can put it here again.
        item("openWith") {
            Menu {
                OpenWithItems(url: fileURL)
            } label: {
                Label("Open With", systemImage: "arrow.up.forward.app")
            }
            .menuIndicator(.hidden)
            .help("Open in another app")
        }
        .defaultCustomization(.hidden)
    }

    /// The pill is the last of the page's controls to go into the » menu as the window narrows (macOS 26.1).
    @ToolbarContentBuilder
    private var viewsItem: some CustomizableToolbarContent {
        if #available(macOS 27, *) {
            viewsBase.visibilityPriority(.init(higherThan: .high))
        } else if #available(macOS 26.1, *) {
            viewsBase.visibilityPriority(.high)
        } else {
            viewsBase
        }
    }

    private var viewsBase: some CustomizableToolbarContent {
        item("views") { ViewPillItem(page: page).fixedSize() }
    }

    /// The space between the zoom button and the pill. Before macOS 26 its items have no capsules to split.
    @ToolbarContentBuilder
    private var gap: some CustomizableToolbarContent {
        if #available(macOS 26, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
    }

    /// The supporter's spot pays for the free app, so Customize Toolbar can't drag it out (see `SpotGuard`
    /// for the toolbar's own menu); a one-time purchase hides it. It draws its own capsule, the toolbar's
    /// glass with the theme's primary over it: the one coloured capsule in the bar.
    private var supporterItem: some CustomizableToolbarContent {
        ToolbarItem(id: SpotGuard.item, placement: .principal) {
            if app.showsSupporter, let supporter = Supporter.current {
                SupporterPill(supporter: supporter, theme: page.theme, compact: compactSupporter) { aboutSpot = true }
            }
        }
        .customizationBehavior(.disabled)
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
        page.setTheme(dark: scheme == .dark)
        page.lossy = document.lossy
        page.load(text: document.text, filename: fileURL?.lastPathComponent, url: fileURL)
        // A new, empty page is for writing. Files, and the welcome page, open for reading.
        if fileURL == nil, document.text.isEmpty { page.setEditing(true) }
        // The page is laid out a moment after it appears.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { scrollToPendingAnchor() }
    }

    /// A link, `hashbrown://open` or Search in Files named a section or a line of this file.
    private func scrollToPendingAnchor() {
        guard let url = fileURL?.standardizedFileURL, let anchor = Anchors.pending.removeValue(forKey: url) else { return }
        switch anchor {
        case .heading(let heading): page.scrollToHeading(heading)
        case .line(let line): page.scrollToLine(line)
        }
    }
}

/// View › Theme: the page's appearance, the themes chosen last (each with its paint), and All Themes…, which
/// opens Settings › Appearance. It listed every theme before: 84 items.
struct ThemeMenu: View {
    /// The theme the front page shows now.
    var shown: HBTheme?
    @ObservedObject private var app = AppState.shared

    var body: some View {
        ForEach(AppState.Appearance.allCases) { appearance in
            Toggle(appearance.title, isOn: Binding(get: { app.appearance == appearance }, set: { if $0 { app.appearance = appearance } }))
        }
        Divider()
        Section("Recent") {
            ForEach(app.recentThemes.compactMap(ThemePair.named)) { pair in
                Toggle(isOn: Binding(get: { app.theme(dark: dark).id == pair.id }, set: { _ in PaintBox.choose(pair, forDark: dark) })) {
                    Label { Text(pair.name) } icon: { Image(nsImage: Self.paint(pair)) }
                }
            }
        }
        Divider()
        Button("All Themes…") { Self.openAll() }
    }

    /// The page a pick goes to: the one the front window shows.
    private var dark: Bool { shown?.isDark ?? PaintBox.showingDark }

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

/// The spot leaves the toolbar only with a key. A right-click on it brings up the toolbar's own menu, and
/// Remove Item there takes it out, though the item is marked as not for customizing (seen on macOS 26.5:
/// the spot went, and stayed gone after a relaunch). So it's put back when it goes, and when a window
/// comes up with a saved arrangement that lacks it. The menu itself can't be kept off the spot: the
/// toolbar takes the click before any view in the item does, a view of AppKit's included (tried).
@MainActor
enum SpotGuard {
    /// A toolbar shows only the items its saved arrangement names, so each new bar gets a new name: under
    /// "hashbrown.bar" the zoom button and the pill would be missing, and under "hashbrown.toolbar", the name
    /// before the bar was icons in groups, the gaps too.
    nonisolated static let toolbar = "hashbrown.bar.2"
    nonisolated static let item = "supporter"
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        let center = NotificationCenter.default
        center.addObserver(forName: NSToolbar.didRemoveItemNotification, object: nil, queue: .main) { note in
            let toolbar = note.object as? NSToolbar
            // A turn later: the toolbar is still taking the item out.
            DispatchQueue.main.async { MainActor.assumeIsolated { restore(in: toolbar) } }
        }
        center.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { note in
            let toolbar = (note.object as? NSWindow)?.toolbar
            MainActor.assumeIsolated { restore(in: toolbar) }
        }
    }

    static func restore(in toolbar: NSToolbar?) {
        guard let toolbar, toolbar.identifier == Self.toolbar, AppState.shared.showsSupporter else { return }
        guard !toolbar.items.contains(where: { $0.itemIdentifier.rawValue == item }) else { return }
        // Where the toolbar has it by default: after the last item still there that comes before it in
        // the default order. The toolbar saves its arrangement, so a spot put back anywhere else would
        // stay there.
        let defaults = toolbar.delegate?.toolbarDefaultItemIdentifiers?(toolbar) ?? []
        let before = Set(defaults.prefix { $0.rawValue != item })
        let place = toolbar.items.lastIndex { before.contains($0.itemIdentifier) }.map { $0 + 1 } ?? 0
        toolbar.insertItem(withItemIdentifier: NSToolbarItem.Identifier(item), at: place)
    }
}

/// A soft wash of the theme's colours, from its primary through its second colour to its highlight, for
/// the space the toolbar's glass floats in. The glass is the system's own and takes the colour up.
struct ThemeWash: View {
    let theme: HBTheme
    /// The strip under the bar, where the wash fades into the page.
    var fading = false

    var body: some View {
        let wash = LinearGradient(stops: BarWash.stops(theme).map { .init(color: Color(nsColor: $0.color), location: $0.at) },
                                  startPoint: .leading, endPoint: .trailing)
        Group {
            if fading {
                wash.mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)).frame(height: BarWash.fade)
            } else {
                wash
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The button about the spot, as an AppKit button. A second SwiftUI control in a toolbar item is read out
/// with the first one's name in every window after the first (seen on macOS 26.5 and 27.3: this button as
/// "Supported by" and the supporter's name); an AppKit button's name is its own.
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
/// one in the bar: the theme's primary over the glass, with a rim of it.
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
                    // the tinted glass as they did on plain glass (BarWash.smallWords).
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
        .modifier(PillSurface(shape: Capsule(), tint: Color(nsColor: theme.primary).opacity(BarWash.spotTint(theme)),
                              rim: Color(nsColor: theme.primary).opacity(BarWash.spotRim(theme))))
    }
}

extension CustomizableToolbarContent {
    /// Without the system's capsules behind the items: each draws its own (`ItemCapsule`, and the spot's).
    /// On macOS 27.3 the toolbar decided whether an item fitted by its width without the capsule's ends and
    /// then laid it out with them, so at the edge of the » menu it laid itself out again at every frame,
    /// for good: 90% of a core with nothing happening, at the window’s default width of 820 points and in
    /// bands a few points wide about every 44 points (`checkToolbarSettles`).
    @ToolbarContentBuilder func ownCapsules() -> some CustomizableToolbarContent {
        if #available(macOS 26, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}

/// A toolbar item's own capsule, the system's glass, since the shared one is off (`ownCapsules`). Before
/// macOS 26 toolbar items have none.
struct ItemCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.modifier(PillSurface(shape: Capsule()))
        } else {
            content
        }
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

/// The same glass as the system's toolbar capsules. Before macOS 26, a material.
struct PillSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    /// A colour laid over the glass, and the rim that goes with it: the spot's.
    var tint: Color?
    var rim: Color?

    func body(content: Content) -> some View {
        #if APP_CHECKS
        // Glass drawn off screen comes out as its own refraction map, colours and no words, so the checks'
        // pictures of the spot have the material.
        material(content)
        #else
        if #available(macOS 26, *) {
            content.glassEffect(tint.map { .regular.tint($0) } ?? .regular, in: shape)
                .overlay(shape.strokeBorder(rim ?? .clear).allowsHitTesting(false))
        } else {
            material(content)
        }
        #endif
    }

    private func material(_ content: Content) -> some View {
        content
            .background(shape.fill(tint ?? .clear))
            .background(shape.fill(.regularMaterial))
            // Inside the shape: a line drawn half outside it is cut off where the view ends.
            .overlay(shape.strokeBorder(rim ?? Color.primary.opacity(0.12)).allowsHitTesting(false))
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
        // The bar's glass, with a rim of the theme's focus colour.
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
/// Four groups, each its own capsule of the toolbar's glass: the block's style, text, lists, insert.
struct EditBar: View {
    @ObservedObject var page: PageController
    var body: some View {
        if #available(macOS 26, *) {
            // Glass shapes side by side are drawn together, as the toolbar's are.
            GlassEffectContainer(spacing: 8) { groups }
        } else {
            groups
        }
    }

    private var groups: some View {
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
            group {
                style("Bold", "⌘B", "bold", page.format.bold) { page.toggleTrait(.boldFontMask) }
                style("Italic", "⌘I", "italic", page.format.italic) { page.toggleTrait(.italicFontMask) }
                style("Strikethrough", "⇧⌘X", "strikethrough", page.format.strike) { page.toggleStrike() }
                style("Code", "⇧⌘C", "chevron.left.forwardslash.chevron.right", page.format.code) { page.toggleCode() }
                button("Link", "⌘K", "link", false) { page.makeLink() }
            }
            group {
                button("Bulleted List", "⇧⌘8", "list.bullet", page.format.style == .bullets) { page.setStyle(.bullets) }
                button("Numbered List", "⇧⌘7", "list.number", page.format.style == .numbers) { page.setStyle(.numbers) }
                button("Task List", "⇧⌘9", "checklist", page.format.style == .tasks) { page.setStyle(.tasks) }
            }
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
            .padding(4)
            .modifier(PillSurface(shape: Capsule()))
    }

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

/// Where in a file to open it: a section, by its heading's anchor, or a line of the file, counting from 1.
enum Anchor: Equatable {
    case heading(String)
    case line(Int)
}

/// What Check Links found: each link that leads nowhere, and why. Clicking one shows it on the page.
private struct LinkReportSheet: View {
    @ObservedObject var page: PageController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let report = page.linkReport ?? LinkReport()
        VStack(alignment: .leading, spacing: 12) {
            Text(title(report)).font(.title3.bold())
            Text(detail(report))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !report.issues.isEmpty {
                List(Array(report.issues.enumerated()), id: \.offset) { _, issue in
                    Button {
                        page.reveal(issue.link)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(issue.link.text.isEmpty ? issue.link.target : issue.link.text).fontWeight(.medium)
                            Text(issue.link.target).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            Text(issue.problem).font(.caption).foregroundStyle(.red)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Show this link on the page")
                }
                .frame(minHeight: 120, maxHeight: 280)
            }
            HStack {
                if report.checkingWeb {
                    ProgressView().controlSize(.small)
                    Text("Asking \(report.web) web \(report.web == 1 ? "address" : "addresses")…").foregroundStyle(.secondary)
                }
                Spacer()
                if report.web > 0, !report.checkedWeb {
                    Button("Check Web Links") { page.checkWebLinks() }
                        .disabled(report.checkingWeb)
                        .help("Asks each web address’s server whether the page is there")
                }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func title(_ report: LinkReport) -> String {
        if report.total == 0 { return "This page has no links" }
        if report.issues.isEmpty { return report.checkedWeb || report.web == 0 ? "Every link works" : "Links to files and headings work" }
        return report.issues.count == 1 ? "1 link leads nowhere" : "\(report.issues.count) links lead nowhere"
    }

    private func detail(_ report: LinkReport) -> String {
        if report.total == 0 { return "Nothing to check." }
        let local = report.total - report.web
        var parts = ["\(local) to files and headings, checked."]
        if report.web > 0 {
            parts.append(report.checkedWeb ? "\(report.web) web addresses, checked." : "\(report.web) web addresses, not asked yet: checking them contacts their servers.")
        }
        return parts.joined(separator: " ")
    }
}

private struct SourcePane: View {
    @Binding var text: String
    var editable: Bool
    var theme: HBTheme
    var matchingRange: NSRange?
    var onEdit: (String) -> Void
    var onSelection: (NSRange) -> Void
    var body: some View {
        SourceRepresentable(text: text, editable: editable, theme: theme, matchingRange: matchingRange, onEdit: onEdit, onSelection: onSelection)
    }
}

@MainActor
private struct SourceRepresentable: NSViewRepresentable {
    var text: String
    var editable: Bool
    var theme: HBTheme
    var matchingRange: NSRange?
    var onEdit: (String) -> Void
    var onSelection: (NSRange) -> Void
    func makeNSView(context: Context) -> NSScrollView {
        let textView = SourceTextView()
        textView.allowsUndo = true
        textView.isRichText = false
        textView.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        textView.string = text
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
        guard let textView = scroll.documentView as? NSTextView else { return }
        textView.isEditable = editable
        textView.backgroundColor = theme.codeBackground
        textView.textColor = theme.codeInk
        textView.insertionPointColor = theme.accent
        textView.selectedTextAttributes = [.backgroundColor: theme.selection, .foregroundColor: theme.ink]
        (textView as? SourceTextView)?.counterpartRange = matchingRange
        context.coordinator.theme = theme
        textView.setAccessibilityHelp(matchingRange == nil ? nil : "Corresponding source block marked in the gutter. Click its marker to jump there.")
        var replaced = false
        if textView.string != text, textView.window?.firstResponder !== textView {
            (textView as? SourceTextView)?.replace(with: text)
            replaced = true
        }
        // Typing colours as it goes (the coordinator); here, a new text or theme.
        if replaced || context.coordinator.colouredTheme != theme.id {
            context.coordinator.colouredTheme = theme.id
            textView.colourMarkdown(theme: theme)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(onEdit: onEdit, onSelection: onSelection) }
    final class Coordinator: NSObject, NSTextViewDelegate {
        let onEdit: (String) -> Void
        let onSelection: (NSRange) -> Void
        var theme: HBTheme = .paper
        var colouredTheme: String?
        init(onEdit: @escaping (String) -> Void, onSelection: @escaping (NSRange) -> Void) {
            self.onEdit = onEdit
            self.onSelection = onSelection
        }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            view.colourMarkdown(theme: theme)
            onEdit(view.string)
            onSelection(view.selectedRange())
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            onSelection(view.selectedRange())
        }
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

/// Reveal in Finder, and every app that can open the file, the one used last first. For File → Open With,
/// and for the toolbar's item when Customize Toolbar has put it there.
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

/// Gives its window the documents' tabbing identifier as it's put in one, before the window is shown.
struct WindowTabbing: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { TabbingView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class TabbingView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.tabbingIdentifier = DocumentTabbing.identifier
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

    @MainActor
    final class Coordinator {
        private var source: DispatchSourceFileSystemObject?
        private var url: URL?
        /// Bumped by every start and stop, so a retry scheduled before either does nothing.
        private var generation = 0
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
                        self.reload()
                    } else {
                        // Most apps save by swapping in a new file, which ends this watch. Watch the new one.
                        self.later(0.2, token) { $0.start(); $0.reload() }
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
            guard let url, let data = try? Data(contentsOf: url), let disk = String(data: data, encoding: .utf8),
                  disk != text, page?.windowDocument?.isDocumentEdited != true else { return }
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
