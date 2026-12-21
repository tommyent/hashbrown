import AppKit
import Combine
import SwiftUI

/// The command palette (⇧⌘P), the Rex way: a list of commands, typed to narrow. A row with › doesn't run; it
/// opens a next step inside the palette (→ or ↩ goes in, ← or Esc comes back). The model is here and the view is
/// thin, so the checks can drive it as the keys do.
@MainActor
final class Palette: ObservableObject {
    enum Step: Hashable {
        case templates
        case commands, themes, headings, recent, files, search, backlinks, sidebar, zoom, rename, saveWorkspace
        case font(WritableKeyPath<Typography, String>), fileFont, headingFonts, headingColors, ink(Int)
        case textSize, spacing, readingWidth, editingWidth, alignment, numbers, covers, indentWidth, appearance
    }

    struct Row: Identifiable {
        let id: String
        var symbol: String
        var title: String
        var detail = ""
        var key = ""
        /// The step it opens, for a row with ›.
        var opens: Step?
        /// For a row that can be ticked: whether it is.
        var ticked: Bool?
        var paint: ThemePair?
        var keywords = ""
        var sampleFont: String?
        var run: () -> Void = {}
    }

    let page: PageController
    let workspace: Binding<Workspace>
    @Published private(set) var steps: [Step]
    @Published var query = "" {
        didSet {
            guard query != oldValue else { return }
            let first = selected == 0
            selected = 0
            if first && step == .themes { tryTheme() }
            if step == .search || step == .files { updateResults() }
            scheduleFontPreview()
        }
    }
    @Published var selected = 0 { didSet { if selected != oldValue { tryTheme(); scheduleFontPreview() } } }
    @Published private(set) var found: [ContentSearch.FileHits] = []
    /// Called as the palette closes.
    var onClose: () -> Void = {}
    /// The theme the page had as Change Theme opened, put back by Esc.
    private var themeBefore: HBTheme?
    private var fontRows: [Row] = []
    private lazy var templateRows = templateCommands
    private lazy var themeDraft = page.themeDraft
    private var fontTask: Task<Void, Never>?
    private var searching: Task<Void, Never>?
    private var loadingFolders = false
    @Published private(set) var searchPending = false
    private let heldFolders = SidebarHold()
    private var listing: AnyCancellable?
    private var folderFiles: [URL] = []
    @Published private var fileRows: [Row] = []
    static let zoomLevels = [75, 90, 100, 110, 125, 150, 175, 200]

    init(page: PageController, workspace: Binding<Workspace>, start: Step = .commands) {
        self.page = page
        self.workspace = workspace
        steps = []
        enter(start)
    }

    var step: Step { steps.last ?? .commands }

    /// What typing replaces as a step opens with a name in its field: the file's name up to its extension, or the
    /// whole workspace name. (With the caret at the end, typing "Renamed" made "notes.mdRenamed" on m1.)
    var suggestion: NSRange? {
        let name = query as NSString
        switch step {
        case .rename: return NSRange(location: 0, length: (name.deletingPathExtension as NSString).length)
        case .saveWorkspace: return NSRange(location: 0, length: name.length)
        default: return nil
        }
    }

    /// The field is the answer here (a name), not a filter.
    var takesText: Bool { [.rename, .saveWorkspace, .search].contains(step) }

    var placeholder: String {
        switch step {
        case .commands: "Search commands…"
        case .templates: "Search templates…"
        case .themes: "Search themes…"
        case .font: "Search fonts…"
        case .fileFont: "Search fonts for this file…"
        case .headingFonts, .headingColors: "Choose a heading level…"
        case .ink: "Choose a heading color…"
        case .textSize: "Text size in points…"
        case .spacing: "Line spacing in points…"
        case .readingWidth: "Reading width in points…"
        case .editingWidth: "Editing width in points…"
        case .alignment: "Page alignment…"
        case .numbers: "Editor line numbers…"
        case .covers: "Note covers…"
        case .indentWidth: "Spaces per heading level…"
        case .appearance: "Choose light, dark or system appearance…"
        case .headings: "Go to a heading…"
        case .backlinks: "Filter backlinks…"
        case .recent, .files: "Search files…"
        case .search: "Search inside this window’s folders…"
        case .sidebar: "Show in the sidebar…"
        case .zoom: "Zoom to…"
        case .rename: "New file name"
        case .saveWorkspace: "Workspace name"
        }
    }

    // MARK: Keys

    func move(_ by: Int) {
        let count = rows.count
        guard count > 0 else { return }
        selected = min(max(selected + by, 0), count - 1)
    }

    /// ↩: a step's row goes in; any other runs.
    func submit() {
        let rows = rows
        guard rows.indices.contains(selected) else { return }
        if let next = rows[selected].opens { enter(next) } else { rows[selected].run() }
    }

    /// →: goes into a row with ›. Says whether it did, so the caret can move otherwise.
    @discardableResult
    func goIn() -> Bool {
        let rows = rows
        guard rows.indices.contains(selected), let next = rows[selected].opens else { return false }
        enter(next)
        return true
    }

    /// Let the field move the caret, collapse a selection or compose text before using Left to go back.
    func goBackWithLeft(selection: NSRange) -> Bool {
        guard steps.count > 1, selection.location == 0, selection.length == 0 else { return false }
        back()
        return true
    }

    /// Esc goes back a step, or closes from the first. Leaving Change Theme puts the page's theme back.
    func back() {
        stopListing()
        endFontPreview()
        restoreTheme()
        fontRows = []
        guard steps.count > 1 else { return close() }
        steps.removeLast()
        query = ""
        selected = 0
    }

    func close() {
        endFontPreview()
        restoreTheme()
        stopListing()
        onClose()
    }

    private func enter(_ next: Step) {
        let previousQuery = query
        steps.append(next)
        switch next {
        case .commands:
            query = ""
        case .themes:
            themeBefore = page.theme
            query = ""
        case .font(let key):
            fontRows = fonts(key)
            query = ""
        case .fileFont:
            fontRows = fileFonts
            query = ""
        case .backlinks:
            query = ""
            listBacklinks()
        case .files, .search:
            query = ""
            listFolders()
        case .rename: query = page.fileURL?.lastPathComponent ?? ""
        case .saveWorkspace: query = workspace.wrappedValue.name ?? workspace.wrappedValue.folders.first?.lastPathComponent ?? ""
        default: query = ""
        }
        // On the one in use, where there is one.
        selected = next == .commands || next == .sidebar ? 0 : (rows.firstIndex { $0.ticked == true } ?? 0)
        if next == .sidebar {
            let words = previousQuery.lowercased()
            if words.contains("html") { selected = 1 }
            if words.contains("hidden"), rows.count > 2 { selected = 2 }
        }
        tryTheme()
        scheduleFontPreview()
    }

    /// Only redraw after the pointer or the arrow keys have settled on a family.
    private func scheduleFontPreview() {
        guard !fontRows.isEmpty else { return }
        fontTask?.cancel()
        let rows = rows
        guard rows.indices.contains(selected), let family = rows[selected].sampleFont else {
            endFontPreview()
            return
        }
        let file = page.fileURL
        let choice = step
        fontTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard let self, self.step == choice, self.page.fileURL == file else { return }
            let page = self.page
            guard !page.widgets.liveViews.contains(where: {
                ($0 as? HTMLBlockView)?.editing == true || ($0 as? MermaidBlockView)?.editing == true
            }) else { return }
            var original = Typography.current
            original.text = page.pageOptions.fontFamily ?? original.text
            var style = original
            switch choice {
            case .fileFont: style.text = family
            case .font(let key):
                // A file with its own font keeps it when the global choice changes.
                if key != \.text || page.pageOptions.fontFamily == nil { style[keyPath: key] = family }
            default: return
            }
            self.showFont(style == original ? nil : style)
        }
    }

    func endFontPreview() {
        fontTask?.cancel()
        fontTask = nil
        showFont(nil)
    }

    private func showFont(_ style: Typography?) {
        guard page.fontPreview != style else { return }
        var normal = Typography.current
        normal.text = page.pageOptions.fontFamily ?? normal.text
        let old = page.fontPreview ?? normal
        page.fontPreview = style
        var next = style ?? normal
        next.interface = old.interface
        guard next != old else { return }
        page.redrawFont()
    }

    private func tryTheme() {
        guard step == .themes, let before = themeBefore else { return }
        let choices = rows
        let pair = choices.indices.contains(selected) ? choices[selected].paint : nil
        page.preview(pair?.look(dark: AppState.shared.showsDark) ?? before)
    }

    private func restoreTheme() {
        guard step == .themes, let before = themeBefore else { return }
        page.preview(before)
        themeBefore = nil
    }

    // MARK: Rows

    var rows: [Row] {
        switch step {
        case .commands: return narrowed(commands)
        case .templates: return narrowed(templateRows)
        case .themes: return narrowed(themes)
        case .headings: return headings
        case .backlinks: return narrowed(fileRows)
        case .recent: return narrowed(StartPane.recent(StartPane.recentFiles(), limit: 30).map(fileRow))
        case .files: return fileRows + [Row(id: "choose", symbol: "folder", title: "Choose a File…", key: "⌘O") { [weak self] in
            self?.close()
            NSDocumentController.shared.openDocument(nil)
        }]
        case .search: return matches
        case .sidebar: return narrowed(sidebar)
        case .zoom: return narrowed(zoom)
        case .rename: return rename
        case .saveWorkspace: return saveWorkspace
        case .font, .fileFont: return narrowed(fontRows)
        case .headingFonts, .headingColors:
            let style = Typography.current
            return narrowed(style.headings.indices.map { i in
                let heading = style.headings[i]
                return Row(id: "heading-\(i)", symbol: "textformat", title: "Heading \(i + 1)",
                           detail: step == .headingFonts ? familyName(heading.family) : heading.ink.rawValue.capitalized,
                           opens: step == .headingFonts ? .font(\.headings[i].family) : .ink(i), keywords: "h\(i + 1)")
            })
        case .ink(let i): return choices(\.headings[i].ink, Typography.Ink.allCases) { $0.rawValue.capitalized }
        case .textSize: return points(\.size, 11...28)
        case .spacing: return points(\.spacing, 0...16)
        case .readingWidth: return points(\.readingWidth, 360...1600, by: 20)
        case .editingWidth: return points(\.editingWidth, 360...1600, by: 20)
        case .alignment: return choices(\.leftAligned, [false, true]) { $0 ? "Left" : "Center" }
        case .numbers: return choices(\.lineNumbers, Typography.Numbers.allCases) { $0.rawValue.capitalized }
        case .covers: return choices(\.covers, Typography.Covers.allCases) { $0.rawValue }
        case .indentWidth: return choices(\.indentWidth, Array(1...8)) { "\($0)" }
        case .appearance:
            let app = AppState.shared
            return narrowed(AppState.Appearance.allCases.map { mode in
                Row(id: mode.rawValue, symbol: "circle.lefthalf.filled", title: mode.title,
                    ticked: mode == app.appearance, run: closing { app.appearance = mode })
            })
        }
    }

    /// Match common names too, e.g. “body font” for Page Font.
    private func narrowed(_ rows: [Row]) -> [Row] {
        let words = query.lowercased().split(separator: " ")
        guard !words.isEmpty else { return rows }
        return rows.filter { row in
            let text = (row.title + " " + row.keywords).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    func closing(_ action: @escaping () -> Void) -> () -> Void {
        { [weak self] in
            self?.close()
            action()
        }
    }

    private var commands: [Row] {
        let page = page
        let folders = !workspace.wrappedValue.folders.isEmpty
        var rows = [Row(id: "theme", symbol: "paintpalette", title: "Change Theme", opens: .themes)]
        rows.append(Row(id: "pageFont", symbol: "textformat", title: "Change Page Font", detail: familyName(Typography.current.text),
                        opens: .font(\.text), keywords: "body text typeface"))
        if page.kind == .markdown, page.fileURL != nil {
            rows.append(Row(id: "fileFont", symbol: "doc.text", title: "Change Font for This File",
                            detail: page.pageOptions.fontFamily.map(fileFamilyName) ?? "Global", opens: .fileFont, keywords: "page text typeface"))
        }
        if page.kind == .markdown, !page.headings.isEmpty { rows.append(Row(id: "headings", symbol: "number", title: "Go to Heading", key: "⌃⌘O", opens: .headings)) }
        if page.kind == .markdown, page.fileURL != nil {
            rows.append(Row(id: "backlinks", symbol: "link", title: "Show Backlinks", opens: .backlinks, keywords: "wiki incoming links references linked notes"))
        }
        rows.append(Row(id: "recent", symbol: "clock", title: "Open Recent", opens: .recent))
        rows.append(Row(id: "files", symbol: "doc", title: "Open File", opens: .files))
        if page.folderReview != nil {
            rows.append(Row(id: "endFolderReview", symbol: "xmark", title: "End Folder Review",
                            run: closing { page.folderReview = nil }))
        } else if let folder = page.fileURL?.deletingLastPathComponent() {
            let hidden = workspace.wrappedValue.hidden
            rows.append(Row(id: "reviewFolder", symbol: "checklist", title: "Review This Folder",
                            detail: folder.lastPathComponent, keywords: "folder review queue",
                            run: closing { page.folderReview = FolderReview(folder, hidden: hidden) }))
        }
        if folders {
            rows.append(Row(id: "search", symbol: "text.magnifyingglass", title: "Search in Folder", opens: .search))
            rows.append(Row(id: "sidebar", symbol: "sidebar.leading", title: "Show in Sidebar", opens: .sidebar,
                            keywords: "include json html files hidden folders unhide"))
        }
        rows.append(Row(id: "zoom", symbol: "plus.magnifyingglass", title: "Zoom", detail: "\(page.zoomPercent)%", opens: .zoom))
        rows.append(contentsOf: fontCommands)
        if page.fileURL != nil, page.windowDocument != nil { rows.append(Row(id: "rename", symbol: "character.cursor.ibeam", title: "Rename File…", opens: .rename, keywords: "tab")) }
        if folders { rows.append(Row(id: "saveWorkspace", symbol: "square.stack.3d.up", title: "Save Workspace…", opens: .saveWorkspace)) }
        if page.canToggleEditing {
            rows.append(Row(id: "edit", symbol: "pencil", title: page.editing ? "Stop Editing" : "Edit", key: "⌘E", run: closing { page.setEditing(!page.editing) }))
        }
        if page.kind == .markdown {
            rows.append(Row(id: "beside", symbol: "rectangle.split.2x1", title: "Markdown Beside the Page", key: "⌘R",
                            keywords: "source preview split", run: closing { page.toggleSource() }))
        }
        if page.canCommentSelection {
            rows.append(Row(id: "comment", symbol: "bubble.left", title: "Comment…", key: "⇧⌘M", run: closing { page.openCommentComposer() }))
        }
        if Rex.path != nil, page.canChat {
            rows.append(Row(id: "chat", symbol: "bubble.left.and.bubble.right", title: "Chat with Agent", keywords: "rex send message claude codex",
                            run: closing { page.toggleChat() }))
        }
        if page.canCompare {
            let git = page.localReview == nil
            rows.append(Row(id: "changes", symbol: "clock.arrow.circlepath", title: git ? "Version History" : "Local History",
                            keywords: git ? "changes versions git commits" : "changes versions", run: closing { page.toggleHistory() }))
            rows.append(Row(id: "compareVersion", symbol: "doc.on.doc", title: "Compare with Selected Version", key: "⌃⌘D",
                            keywords: git ? "git diff" : "diff", run: closing { page.toggleDiff() }))
            rows.append(Row(id: "margin", symbol: "plusminus", title: "Mark Changes in the Margin", ticked: page.showChanges,
                            run: closing { page.toggleChanges() }))
            if page.canMarkReviewed {
                rows.append(Row(id: "markReviewed", symbol: "checkmark", title: "Mark Changes as Reviewed", run: closing { page.markReviewed() }))
            }
        }
        rows.append(Row(id: "pdf", symbol: "doc.richtext", title: "Export as PDF…", key: "⇧⌘E", run: closing { page.exportPDF() }))
        if page.kind == .markdown {
            rows.append(Row(id: "htmlExport", symbol: "globe", title: "Export as HTML…", keywords: "web page",
                            run: closing { page.exportHTML() }))
        }
        if page.kind == .markdown { rows.append(Row(id: "links", symbol: "checkmark.circle", title: "Check Links…", key: "⌃⌘L", run: closing { page.checkLinks() })) }
        if page.canReviewSpelling {
            rows.append(Row(id: "spelling", symbol: "text.badge.checkmark", title: "Review Spelling…", keywords: "check typos corrections", run: closing { page.toggleSpellingReview() }))
        }
        rows.append(Row(id: "find", symbol: "magnifyingglass", title: "Find in This File…", key: "⌘F", run: closing { page.showFindBar() }))
        if ClosedTabs.shared.canReopen {
            rows.append(Row(id: "reopenTab", symbol: "arrow.uturn.backward", title: "Reopen Closed Tab", key: "⇧⌘T", run: closing { ClosedTabs.shared.reopen() }))
        }
        rows.append(Row(id: "stats", symbol: "textformat.123", title: "Word Count & Statistics", detail: page.statsVisible ? page.statsPillText : "", key: "⌥⌘I", run: closing { page.showStats = true }))
        rows.append(Row(id: "wordCount", symbol: "character.textbox", title: AppState.shared.showWordCount ? "Hide Word Count" : "Show Word Count", run: closing { AppState.shared.showWordCount.toggle() }))
        // The menus' workspace commands, so "workspace" typed here finds more than Save: each saved one by its name.
        let workspace = workspace
        rows.append(Row(id: "addFolder", symbol: "folder.badge.plus", title: "Add Folder…", run: closing { workspace.wrappedValue.add(Workspace.chooseFolders()) }))
        rows.append(Row(id: "newWorkspace", symbol: "square.stack.3d.up", title: "New Workspace…", run: closing {
            if let made = Workspace.createInteractive() {
                SidebarOpen.openWorkspace(made)
                StartWindow.close()
            }
        }))
        for saved in AppState.shared.workspaces {
            guard let name = saved.name else { continue }
            rows.append(Row(id: "workspace " + name, symbol: "square.stack.3d.up", title: "Open Workspace “\(name)”", run: closing { SidebarOpen.openWorkspace(saved) }))
        }
        rows.append(contentsOf: actionCommands)
        rows.append(Row(id: "themeGuide", symbol: "book", title: "Open Theme Guide", keywords: "custom colors json example",
                        run: closing { AppState.shared.openThemeGuide() }))
        if let themeDraft {
            rows.append(Row(id: "applyTheme", symbol: "paintpalette", title: "Apply Theme from Page", keywords: "custom import colors",
                            run: closing {
                let app = AppState.shared
                app.acceptTheme(forDark: app.showsDark) { try ThemeFile(data: Data(themeDraft.utf8)) }
            }))
        }
        rows.append(contentsOf: layoutCommands)
        for tab in SettingsTab.shown {
            rows.append(Row(id: "settings \(tab.id)", symbol: tab.symbol, title: "Open \(tab.rawValue) Settings…",
                            keywords: "preferences", run: closing {
                AppState.shared.settingsTab = tab
                SettingsView.open()
            }))
        }
        return rows
    }

    private func familyName(_ family: String) -> String { family.isEmpty ? "Default" : family }

    private var fontCommands: [Row] {
        let style = Typography.current
        return [
            Row(id: "codeFont", symbol: "chevron.left.forwardslash.chevron.right", title: "Change Code Font",
                detail: familyName(style.mono), opens: .font(\.mono), keywords: "monospace fixed pitch typeface"),
            Row(id: "interfaceFont", symbol: "sidebar.leading", title: "Change Sidebar and Tabs Font",
                detail: familyName(style.interface), opens: .font(\.interface), keywords: "interface ui typeface"),
            Row(id: "headingFont", symbol: "textformat", title: "Change Heading Font", opens: .headingFonts, keywords: "typeface"),
            Row(id: "textSize", symbol: "textformat.size", title: "Change Text Size", detail: "\(Int(style.size)) pt",
                opens: .textSize, keywords: "font"),
            Row(id: "spacing", symbol: "line.3.horizontal", title: "Change Line Spacing", detail: "\(Int(style.spacing)) pt", opens: .spacing),
            Row(id: "appearance", symbol: "circle.lefthalf.filled", title: "Change Appearance",
                detail: AppState.shared.appearance.title, opens: .appearance, keywords: "light dark mode match system")
        ]
    }

    private var layoutCommands: [Row] {
        let style = Typography.current
        var rows = [
            Row(id: "readingWidth", symbol: "arrow.left.and.right", title: "Change Reading Width", detail: "\(Int(style.readingWidth)) pt", opens: .readingWidth),
            Row(id: "editingWidth", symbol: "arrow.left.and.right", title: "Change Editing Width", detail: "\(Int(style.editingWidth)) pt", opens: .editingWidth),
            Row(id: "alignment", symbol: "text.alignleft", title: "Change Page Alignment", detail: style.leftAligned ? "Left" : "Center", opens: .alignment),
            Row(id: "numbers", symbol: "list.number", title: "Change Editor Line Numbers", detail: style.lineNumbers.rawValue.capitalized, opens: .numbers),
            Row(id: "covers", symbol: "photo", title: "Change Note Covers", detail: style.covers.rawValue, opens: .covers),
            Row(id: "headingColor", symbol: "paintbrush", title: "Change Heading Color", opens: .headingColors),
            Row(id: "colorLevels", symbol: "paintpalette", title: "Color Headings by Level", ticked: style.colorHeadings,
                run: closing { AppState.shared.typography.colorHeadings.toggle() }),
            Row(id: "indent", symbol: "increase.indent", title: "Indent Sections by Heading Level", ticked: style.indentSections,
                run: closing { AppState.shared.typography.indentSections.toggle() })
        ]
        if style.indentSections {
            rows.append(Row(id: "indentWidth", symbol: "increase.indent", title: "Change Spaces per Level",
                            detail: "\(style.indentWidth)", opens: .indentWidth, keywords: "indent width"))
        }
        return rows
    }

    private func fonts(_ key: WritableKeyPath<Typography, String>) -> [Row] {
        let families = key == \.mono ? FontFamilies.fixed : FontFamilies.all
        let current = Typography.current[keyPath: key]
        return ([""] + families).map { family in
            Row(id: "font \(family)", symbol: "textformat", title: familyName(family), ticked: family == current,
                sampleFont: family, run: closing { AppState.shared.typography[keyPath: key] = family })
        }
    }

    /// "Default" would read as the global font here, so the system's is named.
    private func fileFamilyName(_ family: String) -> String { family.isEmpty ? "System Font" : family }

    /// Every family for this file alone, after the row that has it follow the global font again.
    private var fileFonts: [Row] {
        let page = page
        let current = page.pageOptions.fontFamily, global = Typography.current.text
        let reset = Row(id: "globalFont", symbol: "arrow.uturn.backward", title: "Use Global Font", detail: fileFamilyName(global),
                        ticked: current == nil, keywords: "reset", sampleFont: global, run: closing { page.updatePageOptions { $0.fontFamily = nil } })
        return [reset] + ([""] + FontFamilies.all).map { family in
            Row(id: "font \(family)", symbol: "textformat", title: fileFamilyName(family), ticked: family == current,
                sampleFont: family, run: closing { page.updatePageOptions { $0.fontFamily = family } })
        }
    }

    private func points(_ key: WritableKeyPath<Typography, CGFloat>, _ range: ClosedRange<Int>, by step: Int = 1) -> [Row] {
        choices(key, stride(from: range.lowerBound, through: range.upperBound, by: step).map { CGFloat($0) }) { "\(Int($0)) pt" }
    }

    private func choices<T: Equatable>(_ key: WritableKeyPath<Typography, T>, _ values: [T], title: (T) -> String) -> [Row] {
        let current = Typography.current[keyPath: key]
        return narrowed(values.map { value in
            let label = title(value)
            return Row(id: label, symbol: "textformat", title: label, ticked: value == current,
                       run: closing { AppState.shared.typography[keyPath: key] = value })
        })
    }

    private var themes: [Row] {
        let dark = AppState.shared.showsDark
        let current = dark ? AppState.shared.darkTheme : AppState.shared.lightTheme
        return (ThemePair.all + AppState.shared.importedPairs).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map { pair in
            Row(id: pair.id, symbol: "circle.fill", title: pair.name, detail: pair.both ? "light and dark" : pair.light != nil ? "light" : "dark",
                ticked: pair.id == current, paint: pair) { [weak self] in
                // Kept: the setting changes, and every window follows it.
                self?.themeBefore = nil
                PaintBox.choose(pair, forDark: dark)
                self?.close()
            }
        }
    }

    private var headings: [Row] {
        let lines = page.headingLines()
        let page = page
        return page.headings(matching: query).map { heading in
            Row(id: heading.id.uuidString, symbol: "number", title: heading.title,
                detail: String(repeating: "#", count: heading.level) + (lines[heading.id].map { " · line \($0)" } ?? ""),
                run: closing { page.jumpToHeading(heading.id) })
        }
    }

    /// Use the sidebar's listing even when the sidebar is closed or its first scan is still running.
    private func listFolders() {
        let space = workspace.wrappedValue
        let trees = FolderTrees.listing(json: space.includeJSON, html: space.includeHTML, hidden: space.hidden)
        heldFolders.take(space.folders, from: trees)
        listing = trees.$trees.sink { [weak self, folders = space.folders] snapshot in
            guard let self else { return }
            let files = folders.flatMap { snapshot[$0]?.files ?? [] }
            let loading = folders.contains { snapshot[$0] == nil }
            guard files != self.folderFiles || loading != self.loadingFolders else { return }
            self.loadingFolders = loading
            self.folderFiles = files
            self.keepingSelection { self.updateResults(refresh: true) }
        }
    }

    private func listBacklinks() {
        guard let current = page.fileURL else { return }
        let scope = WikiScope(page)
        searchPending = true
        searching = Task { [weak self] in
            let scan = Task.detached(priority: .userInitiated) { scope.notes().backlinks(to: current) }
            let files = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            guard !Task.isCancelled, let self, self.step == .backlinks else { return }
            self.searchPending = false
            guard self.page.fileURL == current, self.page.workspaceFolders == scope.folders,
                  (self.page.workspaceTrees?.hidden ?? []) == scope.hidden else { return }
            self.fileRows = files.map(self.fileRow)
        }
    }

    func stopListing() {
        guard listing != nil || step == .backlinks else { return }
        listing = nil
        heldFolders.take([], from: nil)
        searching?.cancel()
        loadingFolders = false
        searchPending = false
        folderFiles = []
        fileRows = []
        found = []
    }

    /// A folder can finish scanning while the user is choosing a result with the arrow keys.
    private func keepingSelection(_ update: () -> Void) {
        let before = rows
        let hasResults = step == .search || !fileRows.isEmpty
        let previous = hasResults && before.indices.contains(selected) ? before[selected].id : nil
        update()
        selected = previous.flatMap { id in rows.firstIndex { $0.id == id } } ?? 0
    }

    private func updateResults(refresh: Bool = false) {
        if step == .search {
            if refresh && !found.isEmpty {
                let visible = Set(folderFiles)
                found.removeAll { !visible.contains($0.file) }
            } else if !found.isEmpty {
                // Keep only hits the user can still open while the full search catches up.
                let needle = query.trimmingCharacters(in: .whitespaces)
                found = needle.isEmpty ? [] : found.compactMap { file in
                    let hits = file.hits.filter { $0.text.range(of: needle, options: .caseInsensitive) != nil }
                    return hits.isEmpty ? nil : ContentSearch.FileHits(file: file.file, hits: hits)
                }
            }
            search()
        } else {
            let words = query.lowercased().split(separator: " ")
            let matches = folderFiles.lazy.filter { url in
                if words.isEmpty { return true }
                let name = url.lastPathComponent.lowercased()
                return words.allSatisfy { name.contains($0) }
            }
            fileRows = matches.prefix(400).map(fileRow)
        }
    }

    private func fileRow(_ url: URL) -> Row {
        let page = page
        return Row(id: url.path, symbol: "doc.text", title: url.lastPathComponent,
                   detail: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath, run: closing {
            if let open = page.openFile { open(url, nil, false) } else {
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
            }
        })
    }

    private func search() {
        searching?.cancel()
        searchPending = !query.isEmpty && (loadingFolders || !folderFiles.isEmpty)
        guard !query.isEmpty, !folderFiles.isEmpty else { return }
        let (query, files) = (query, folderFiles)
        searching = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) { ContentSearch.search(query, in: files) }.value
            guard let self, !Task.isCancelled else { return }
            self.keepingSelection { self.found = result }
            self.searchPending = self.loadingFolders
        }
    }

    private var matches: [Row] {
        let page = page
        return found.flatMap { file in
            file.hits.map { hit in
                Row(id: "\(file.file.path):\(hit.line)", symbol: "text.magnifyingglass", title: hit.text,
                    detail: "\(file.file.lastPathComponent) · line \(hit.line)", run: closing {
                    if let open = page.openFile { open(file.file, .line(hit.line), false) }
                })
            }
        }
    }

    /// Ticks that stay open: ↩ ticks or unticks one and the palette waits for the next.
    private var sidebar: [Row] {
        let binding = workspace
        let current = binding.wrappedValue
        var rows = [
            Row(id: "json", symbol: "curlybraces", title: "JSON Files", ticked: current.includeJSON) { binding.wrappedValue.includeJSON.toggle() },
            Row(id: "html", symbol: "chevron.left.forwardslash.chevron.right", title: "HTML Files", ticked: current.includeHTML) { binding.wrappedValue.includeHTML.toggle() },
        ]
        for folder in current.hiddenByName {
            rows.append(Row(id: folder.url.path, symbol: "folder", title: folder.url.lastPathComponent, detail: "hidden: \(folder.name)", ticked: false, keywords: "hidden folders unhide") {
                binding.wrappedValue.hidden.remove(folder.url)
            })
        }
        return rows
    }

    private var zoom: [Row] {
        let page = page
        return Self.zoomLevels.map { level in
            Row(id: "\(level)", symbol: "plus.magnifyingglass", title: "\(level)%", ticked: page.zoomPercent == level, run: closing {
                page.zoom(by: CGFloat(level) / 100 / page.zoom, anchor: nil)
            })
        }
    }

    private var rename: [Row] {
        guard let document = page.windowDocument, let url = document.fileURL else { return [] }
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        if name.isEmpty || name.contains("/") || name.hasPrefix(".") {
            return [Row(id: "bad", symbol: "exclamationmark.triangle", title: "Type a file name", detail: "no slash, not starting with a dot")]
        }
        if name == url.lastPathComponent { return [Row(id: "same", symbol: "checkmark", title: "That’s its name now")] }
        if FileManager.default.fileExists(atPath: target.path) {
            return [Row(id: "taken", symbol: "exclamationmark.triangle", title: "“\(name)” is already in this folder")]
        }
        return [Row(id: "rename", symbol: "character.cursor.ibeam", title: "Rename to “\(name)”",
                    detail: (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath, run: closing {
            document.move(to: target) { error in if let error { NSApp.presentError(error) } }
        })]
    }

    private var saveWorkspace: [Row] {
        let binding = workspace
        guard let outcome = SaveWorkspaceSheet.outcome(query, workspace: binding.wrappedValue, saved: AppState.shared.workspaces) else {
            return [Row(id: "bad", symbol: "exclamationmark.triangle", title: "Type a name for the workspace")]
        }
        let folders = binding.wrappedValue.folders.map(\.lastPathComponent).joined(separator: ", ")
        return [Row(id: "save", symbol: "square.stack.3d.up", title: outcome.replaces ? "Replace “\(outcome.name)”" : "Save as “\(outcome.name)”",
                    detail: folders, run: closing {
            var current = binding.wrappedValue
            current.name = outcome.name
            AppState.shared.saveWorkspace(current)
            binding.wrappedValue = current
        })]
    }
}

enum CommandListStyle {
    static let rowHeight: CGFloat = 28
    static let rowRadius: CGFloat = 11
    static let panelRadius: CGFloat = 15
}

extension HBTheme {
    // accentInk only promises contrast for a symbol. Rows also have text.
    var commandInk: NSColor {
        Self.contrast(accentInk, primary) >= 4.5 ? accentInk : Self.onHighlight(primary, page: paper, ink: ink)
    }
}

/// The palette, drawn in the theme: the theme's accent on the selected row.
struct PaletteView: View {
    @ObservedObject var palette: Palette
    @FocusState private var focused: Bool
    @State private var pointerSelection: Int?
    /// Fourteen rows show at once; more scroll.
    static let rowHeight = CommandListStyle.rowHeight
    static let shownRows = 14
    /// Fewer in a short window (PaletteHost), so the list and its key line stay inside it.
    var rowsShown = PaletteView.shownRows

    private var theme: HBTheme { palette.page.theme }
    private func color(_ color: NSColor) -> Color { Color(nsColor: color) }

    var body: some View {
        let rows = palette.rows
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if palette.steps.count > 1 {
                    Button { palette.back() } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.plain)
                        .foregroundStyle(color(theme.muted))
                        .help("Back (← or Esc)")
                        .accessibilityLabel("Back")
                } else {
                    Image(systemName: "magnifyingglass").foregroundStyle(color(theme.muted)).accessibilityHidden(true)
                }
                TextField(palette.placeholder, text: $palette.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .foregroundStyle(color(theme.ink))
                    .focused($focused)
                    .onSubmit { palette.submit() }
                    .onKeyPress(.upArrow) { palette.move(-1); return .handled }
                    .onKeyPress(.downArrow) { palette.move(1); return .handled }
                    .onKeyPress(.rightArrow) { palette.goIn() ? .handled : .ignored }
                    .onExitCommand { palette.back() }
                    .accessibilityLabel(palette.placeholder)
                Text("⇧⌘P").font(.system(size: 11, weight: .medium)).foregroundStyle(color(theme.muted))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(color(theme.tableLine)))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            Rectangle().fill(color(theme.tableLine)).frame(height: 1)
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if rows.isEmpty {
                            Text(palette.searchPending ? "Searching…" :
                                 palette.step == .backlinks && palette.query.isEmpty ? "No notes link to this page." :
                                 palette.step == .search && !palette.query.isEmpty ? "No lines hold that." : "Nothing matches.")
                                .font(.system(size: 13)).foregroundStyle(color(theme.muted))
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).frame(height: Self.rowHeight)
                        }
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            line(row, selected: index == palette.selected)
                                // The row's own id, as ForEach has it: an index here kept a row's old words in the
                                // lazy stack when typing narrowed the list (seen on m1).
                                .id(row.id)
                                .onTapGesture {
                                    palette.selected = index
                                    palette.submit()
                                }
                        }
                    }
                    .background {
                        PalettePointer { index in
                            guard rows.indices.contains(index), palette.selected != index else { return }
                            pointerSelection = index
                            palette.selected = index
                        }
                    }
                    .padding(6)
                }
                .frame(height: CGFloat(min(max(rows.count, 1), rowsShown)) * Self.rowHeight + 12)
                .onChange(of: palette.selected) { _, index in
                    defer { pointerSelection = nil }
                    if pointerSelection != index, rows.indices.contains(index) { reader.scrollTo(rows[index].id) }
                }
                // A step opens on the one in use, which may be far down.
                .onAppear { if rows.indices.contains(palette.selected) { reader.scrollTo(rows[palette.selected].id, anchor: .center) } }
                .onChange(of: palette.steps) { _, _ in
                    let rows = palette.rows
                    if rows.indices.contains(palette.selected) { reader.scrollTo(rows[palette.selected].id, anchor: .center) }
                }
            }
            Rectangle().fill(color(theme.tableLine)).frame(height: 1)
            Text(palette.steps.count == 1 ? "↩ go   → open a step   esc close   ↑↓ move" :
                 palette.takesText ? "↩ go   ← or esc back" : "↩ go   → open a step   ← or esc back   ↑↓ move")
                .font(.system(size: 11)).foregroundStyle(color(theme.muted))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .frame(height: 28)
                .accessibilityHidden(true)
        }
        .frame(idealWidth: 560, maxWidth: 560)
        .background {
            RoundedRectangle(cornerRadius: CommandListStyle.panelRadius, style: .continuous)
                .fill(color(theme.codeBackground))
                .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
        }
        .overlay(RoundedRectangle(cornerRadius: CommandListStyle.panelRadius, style: .continuous).strokeBorder(color(theme.tableLine)))
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
        .onAppear { DispatchQueue.main.async { focused = true; selectSuggestion() } }
        .onChange(of: palette.step) { _, _ in selectSuggestion() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command palette")
    }

    /// Selects the step's suggested name in the field, once SwiftUI has put it there.
    private func selectSuggestion() {
        guard let range = palette.suggestion else { return }
        DispatchQueue.main.async { (NSApp.keyWindow?.firstResponder as? NSTextView)?.setSelectedRange(range) }
    }

    private func line(_ row: Palette.Row, selected: Bool) -> some View {
        let ink = selected ? color(theme.commandInk) : color(theme.ink)
        let muted = selected ? ink : color(theme.muted)
        return HStack(spacing: 10) {
            Group {
                if let paint = row.paint {
                    PaintDot(pair: paint, size: 16).padding(-3.5)
                } else if let ticked = row.ticked, palette.step == .sidebar {
                    Image(systemName: ticked ? "checkmark.square.fill" : "square")
                } else {
                    Image(systemName: row.symbol)
                }
            }
            .frame(width: 18)
            .foregroundStyle(selected ? ink : color(theme.accent))
            .accessibilityHidden(true)
            Text(row.title).font(.system(size: 13, weight: .medium)).foregroundStyle(ink).lineLimit(1).truncationMode(.middle)
            if !row.detail.isEmpty {
                Text(row.detail).font(.system(size: 12)).foregroundStyle(muted).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            if let family = row.sampleFont, !family.isEmpty {
                Text("Aa Bb 123").font(.custom(family, fixedSize: 14)).foregroundStyle(ink).lineLimit(1)
            }
            if row.ticked == true, palette.step != .sidebar { Image(systemName: "checkmark").foregroundStyle(muted).accessibilityHidden(true) }
            if !row.key.isEmpty { Text(row.key).font(.system(size: 12)).foregroundStyle(muted).accessibilityHidden(true) }
            if row.opens != nil { Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(muted).accessibilityHidden(true) }
        }
        .padding(.horizontal, 10)
        .frame(height: Self.rowHeight)
        .background(RoundedRectangle(cornerRadius: CommandListStyle.rowRadius, style: .circular).fill(selected ? color(theme.primary) : .clear))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([row.title, row.detail, row.opens != nil ? "opens a list" : "", row.ticked == true ? "ticked" : ""].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Track the whole row. User scrolling changes the row under a stationary pointer, keyboard scrolling must not.
private struct PalettePointer: NSViewRepresentable {
    var select: (Int) -> Void

    func makeNSView(context: Context) -> Tracker {
        let view = Tracker()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .cursorUpdate], owner: view))
        return view
    }

    func updateNSView(_ view: Tracker, context: Context) { view.select = select }

    final class Tracker: NSView {
        var select: ((Int) -> Void)?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSScrollView.didLiveScrollNotification, object: nil)
            if window != nil, let scroll = enclosingScrollView {
                center.addObserver(self, selector: #selector(followPointer), name: NSScrollView.didLiveScrollNotification, object: scroll)
            }
        }

        override func cursorUpdate(with event: NSEvent) { NSCursor.arrow.set() }
        override func mouseMoved(with event: NSEvent) {
            // The text views underneath also receive the event and set their I-beam.
            DispatchQueue.main.async { [weak self] in self?.followPointer() }
        }

        @objc private func followPointer() {
            guard let window, window.isKeyWindow else { return }
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            guard visibleRect.contains(point) else { return }
            NSCursor.arrow.set()
            select?(Int(point.y / CommandListStyle.rowHeight))
        }
    }
}

/// The palette over the page's top, with its model for as long as it shows.
struct PaletteHost: View {
    @StateObject private var palette: Palette
    @State private var navigation: Any?

    init(page: PageController, workspace: Binding<Workspace>, start: Palette.Step) {
        _palette = StateObject(wrappedValue: Palette(page: page, workspace: workspace, start: start))
    }

    var body: some View {
        GeometryReader { room in
            // The field, the key line and the margins take about 130 points; at 380 points tall the list ran
            // past the window's bottom edge (seen on m1).
            PaletteView(palette: palette, rowsShown: max(1, min(PaletteView.shownRows, Int((room.size.height - 130) / PaletteView.rowHeight))))
                .padding(.horizontal, 8)
                .padding(.top, 14)
                .frame(maxWidth: .infinity)
        }
        // A click beside the palette closes it. Esc is the field's, so without this a palette whose field had
        // lost the keys couldn't be closed at all.
        .background(Color.clear.contentShape(Rectangle()).onTapGesture { palette.close() })
        .onAppear {
            let page = palette.page
            palette.onClose = { page.palette = nil }
            // Esc goes back whatever in the palette's window has the keys, not only when its field does.
            navigation = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [palette] event in
                guard let window = event.window, window === page.textView?.window,
                      (window.firstResponder as? NSTextView)?.hasMarkedText() != true else { return event }
                if event.keyCode == 123, !event.isARepeat,
                   event.modifierFlags.isDisjoint(with: [.shift, .option, .command, .control]),
                   let field = window.firstResponder as? NSTextView, field.isFieldEditor,
                   palette.goBackWithLeft(selection: field.selectedRange()) { return nil }
                guard event.keyCode == 53 else { return event }
                palette.back()
                return nil
            }
        }
        .onDisappear {
            palette.stopListing()
            palette.endFontPreview()
            if let navigation { NSEvent.removeMonitor(navigation) }
            navigation = nil
        }
    }
}
