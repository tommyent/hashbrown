import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct FormatBarState: Equatable {
    var hasSelection = false
    var bold = false
    var italic = false
    var strike = false
    var code = false
    /// What the caret's block is, for the style menu. Nil in a table or picture, or across different blocks.
    var style: BlockStyle?
    /// A table cell has the caret. The page's own caret stays where it was, in some other block.
    var inTable = false
    var styleTitle: String { inTable ? "Table" : style?.title ?? "Style" }
}

struct HeadingEntry: Identifiable, Equatable {
    let id: UUID
    let level: Int
    let title: String
}

@MainActor
final class PageController: ObservableObject {
    @Published var zoom: CGFloat = CGFloat(UserDefaults.hashbrown.object(forKey: "zoom") as? Double ?? 1) {
        didSet { UserDefaults.hashbrown.set(Double(zoom), forKey: "zoom") }
    }
    @Published var showFind = false
    /// The command palette's first step while it shows (⇧⌘P; ⌃⌘O opens it at the headings).
    @Published var palette: Palette.Step?
    @Published private(set) var headings: [HeadingEntry] = []
    @Published private(set) var currentHeading: UUID?
    private var jumpedHeading: UUID?
    /// Counts ⌘F presses, so the find field takes focus again while the bar is already open.
    @Published private(set) var findFocusRequests = 0
    /// A new search starts at its first match; re-running the same one (after a zoom, say) stays put.
    @Published var query = "" { didSet { if query != oldValue { findPosition = 0 } } }
    @Published var findCount = 0
    @Published var findPosition = 0
    /// Match Case and Whole Words.
    @Published var findOptions = TextSearch.Options() { didSet { if findOptions != oldValue { findPosition = 0; refreshFind() } } }
    /// What Replace puts in a match's place, while editing.
    @Published var replacement = ""
    @Published var showSource = false {
        willSet { if !newValue { finishSourceEdit() } }
    }
    @Published var sourceText = ""
    @Published var stats = DocumentStats.zero
    @Published var selectionStats: DocumentStats?
    @Published var showStats = false {
        didSet {
            if showStats != oldValue { statsVisibilityChanged() }
        }
    }
    @Published var htmlSource = false {
        didSet {
            guard htmlSource != oldValue, kind == .html else { return }
            markStatsDirty()
            if htmlSource { selectionDidChangeForStats() } else { clearSelectionStats() }
        }
    }
    typealias BlockStatsCache = [UUID: (block: MDBlock, stats: DocumentStats)]
    var blockStatsCache: BlockStatsCache = [:]
    @Published var pageStatsWork: Task<Void, Never>?
    var statsDirty = true
    var selectionStatsWork: DispatchWorkItem?
    var lastSourceSelection: NSRange?
    #if APP_CHECKS
    var pageCountRuns = 0
    var selectionCountRuns = 0
    #endif
    private var widgetSelectionToken: NotificationToken?
    private var undoTokens: [NotificationToken] = []
    private var wordCountVisibilityToken: NotificationToken?
    private var spellCheckingToken: NotificationToken?
    @Published var jsonKeyQuery = ""
    @Published private(set) var selectedJSONField: Int?
    private(set) var jsonFields: [JSONField] = []
    var jsonMatches: [Int] {
        jsonFields.indices.filter { jsonKeyQuery.isEmpty || jsonFields[$0].key.localizedCaseInsensitiveContains(jsonKeyQuery)
            || jsonFields[$0].pointer.localizedCaseInsensitiveContains(jsonKeyQuery) }
    }
    @Published private(set) var matchingSourceRange: NSRange?
    private(set) var matchingRenderedBlock: UUID?
    @Published var format = FormatBarState()
    @Published var scrolled = false
    @Published var kind: FileKind = .markdown
    @Published private(set) var htmlHasStaticContent = true
    /// What an HTML file's preview leaves out, said in its bar ("3 items hidden: 2 scripts, a canvas").
    @Published private(set) var htmlHiddenNote: String?
    /// Where a JSON file stops parsing, said over the page: it showed its text and "0 fields", with no error.
    @Published private(set) var jsonProblem: JSONProblem?
    /// A JSON page's folds, the ones folded (by opening line), and where its lines start, for the gutter's numbers.
    @Published var jsonFolds: [JSONFold] = []
    @Published var foldedLines: Set<Int> = []
    var lineStarts: [Int] = []
    var sourceLines: [Int] = []
    @Published private(set) var cover: NSImage?
    private var coverPath: String?

    private func refreshCover(force: Bool = false) {
        let mode = Typography.current.covers
        var path: String?
        if mode != .hidden, kind == .markdown, case .code(_, MDBlock.frontMatter, let yaml) = document.blocks.first,
           let line = yaml.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("cover: ") }) {
            path = line.dropFirst(6).trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        guard force || path != coverPath else { return }
        coverPath = path
        var image: NSImage?
        if let path, !path.isEmpty, !path.hasPrefix("/"), !path.contains(":"), let root = baseURL?.resolvingSymlinksInPath() {
            let file = root.appendingPathComponent(path).standardizedFileURL.resolvingSymlinksInPath()
            if file.path.hasPrefix(root.path + "/"), UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true {
                image = NSImage(contentsOf: file)
            }
        }
        if cover !== image { cover = image }
        textView?.setCover(mode == .scroll ? image : nil)
    }

    /// The caret where the JSON stops parsing, in view.
    func revealJSONProblem() {
        guard let problem = jsonProblem, let textView else { return }
        let lines = textView.string.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.indices.contains(problem.line - 1) else { return }
        let before = lines[..<(problem.line - 1)].map { $0 + "\n" }.joined() + String(lines[problem.line - 1].prefix(problem.column - 1))
        let length = (textView.string as NSString).length
        let at = min((before as NSString).length, length)
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: at, length: 0))
        textView.scrollRangeToVisible(NSRange(location: at, length: 0))
        if at < length { flash(NSRange(location: at, length: 1)) }
    }
    /// The page is for reading until Edit is turned on, so a stray key or click never changes the file.
    @Published private(set) var editing = false
    @Published private(set) var theme: HBTheme = .dracula
    @Published var pageOptions = PageOptions()
    @Published var fontPreview: Typography?

    // Review (Review.swift): the page against its last commit, and its links.
    /// Bars in the margin for blocks that differ from the last commit.
    @Published var showChanges = UserDefaults.hashbrown.object(forKey: "showChanges") as? Bool ?? true {
        didSet { UserDefaults.hashbrown.set(showChanges, forKey: "showChanges") }
    }
    /// The line-by-line comparison beside the page.
    @Published var showDiff = false
    @Published var diff: [DiffLine] = []
    @Published var showHistory = false
    @Published var showSpellingReview = false
    /// The chat about this file with an agent in a Rex pane (AgentChatPanel.swift).
    @Published var showChat = false
    @Published var historyCommits: [GitCommit] = []
    @Published var historyLoading = false
    /// The version picked in the history, whose text may still be on its way.
    @Published var selectedBase: GitCommit?
    /// The version whose text the page is compared with now (`headText`): nil for the last commit. Set with that
    /// text, so what the marks, Compare and its name say always comes from the same loaded version.
    @Published var loadedBase: GitCommit?
    @Published var selectedReviewEdit = 0
    @Published var reviewEdits: [ReviewEdit] = []
    /// How many places differ from the last commit, for the toolbar.
    @Published var changeCount = 0
    /// How many places the last rewrite by another app changed, while the page says so ("Updated just now").
    @Published var reloadNotice: Int?
    /// Only an explicit review advances the comparison point.
    var localBase: String?
    var lastDiskText: String?
    var pendingHistory = LocalHistory()
    @Published var localHistory: LocalHistory?
    var historyUnreadable = false
    @Published var selectedLocalID: UUID?
    /// The Check Links sheet is up while there is one.
    @Published var linkReport: LinkReport? { didSet { if linkReport == nil { linkScan?.cancel() } } }
    var linkScan: Task<Void, Never>?
    var linkToOpen: DocumentLink?
    var changes: [String: BlockChange] = [:]
    /// Blocks that follow something the last commit had and the page doesn't.
    var removedBefore: Set<String> = []
    var removedAtEnd = false
    var changeNavigationTarget: Int?
    /// The selected base version, and each of its blocks as Markdown. Nil when there's no committed version.
    var headText: String?
    /// The commit `headText` is from, so what names the comparison names the version its lines are from.
    var headRevision: String?
    /// The commit `historyCommits` was read from. Its first row is the file's newest version there, which is that
    /// commit's text even when later commits left the file alone.
    var historyRevision: String?
    var headBlocks: [String]?
    /// Counts the reads of HEAD (`refreshHead`): one that comes back after a later one began is dropped.
    var headRequest = 0
    var reviewWork: DispatchWorkItem?
    /// Where a `/` being typed sits, and the list of blocks under it (Slash.swift).
    var slashStart: Int?
    /// What opened the list: `/` for blocks, `@` for links to files and headings.
    var slashTrigger: Character = "/"
    var slashList: SlashList?

    var baseURL: URL?
    var fileURL: URL?
    var fileName: String?
    /// The window's sidebar folders, and the top of the repository this file is in.
    var workspaceFolders: [URL] = []
    var workspaceTrees: FolderTrees?
    @Published var folderReview: FolderReview?
    var repoRoot: URL?
    /// Only a committed file has version history. Local comparisons have a single starting point.
    @Published var tracked = false { didSet { if !tracked, showDiff { toggleDiff() } } }
    /// Gives a link's file or address to the app that opens it. (The checks put their own here: nothing they
    /// open may reach this Mac's apps.)
    var handOff: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var revealFile: (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    /// A link to a file that isn't there says so: handed to the system, a click on it did nothing at all. After
    /// the click is over, since a panel raised inside one left the window deaf to clicks.
    var sayMissing: (URL) -> Void = { url in
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = "“\(url.lastPathComponent)” isn’t there"
            alert.informativeText = "This link points to \(url.path). The file may have been moved or renamed. Edit › Check Links… lists every link like it."
            if let window = NSApp.keyWindow { alert.beginSheetModal(for: window) } else { alert.runModal() }
        }
    }
    /// Opens another Markdown file from a link: the file, its `#section` or line, and whether in a new tab.
    var openFile: ((URL, Anchor?, Bool) -> Void)?
    var highlight = true
    var onCommit: ((String) -> Void)?
    let widgets = WidgetFactory()
    var imageKeys: [UUID: (key: String, caption: String)]?
    private(set) var document = MDDocument() {
        didSet {
            imageKeys = nil
            for block in document.blocks { archive[block.id.uuidString] = block }
            headings = document.blocks.compactMap { block in
                if case .heading(let id, let level, let inlines) = block {
                    return HeadingEntry(id: id, level: level, title: inlines.plain)
                }
                return nil
            }
            if !headings.contains(where: { $0.id == currentHeading }) { currentHeading = headings.first?.id }
            markStatsDirty()
            documentChanged()
        }
    }
    /// The page as last read, so an edit rebuilds only the blocks it touched.
    private(set) var shown = MarkdownBridge.Shown()
    /// Every block the page has shown or is about to, by id (see MarkdownBridge.document), since its undo history
    /// last started over (`rebuild`): before that no step is left that could bring one back.
    var archive: [String: MDBlock] = [:]
    /// The change since the page was last read, when there's been exactly one.
    private var pendingEdit: MarkdownBridge.Edit?
    private var editsSinceRead = 0
    /// Reads the whole page after every edit instead of just around it. For the checks, to compare the two.
    var readsWholePage = false
    private(set) var rawText = "" {
        willSet {
            pendingSourceEdit?.cancel()
            pendingSourceEdit = nil
            pendingSourcePane = nil
        }
    }
    private var pendingSourceEdit: DispatchWorkItem?
    private weak var pendingSourcePane: SourceTextView?
    /// Whether this page has any text or blocks in it. An empty Markdown page holds one synthetic
    /// block break (`HBKey.sep`) in its text storage so the caret has a line to sit on; that isn't text.
    var hasText: Bool {
        if !rawText.isEmpty { return true }
        guard let storage = textView?.textStorage, storage.length > 0 else { return false }
        if kind != .markdown { return true }
        var found = false
        storage.enumerateAttribute(HBKey.sep, in: NSRange(location: 0, length: storage.length)) { value, _, stop in
            if (value as? Bool) != true {
                found = true
                stop.pointee = true
            }
        }
        return found
    }
    /// Cached comments for the current Markdown document.
    private(set) var documentComments: [DocumentComment] = []
    /// Whether Format › Comment… is enabled for the current selection.
    @Published var canComment = false
    /// Set once any edit (typing or comment) has been committed to this loaded document.
    var hasCommittedEdits = false
    /// Currently open comment composer or thread popover.
    var activeCommentPopover: NSPopover?
    /// Comment ID whose popover is currently open (strengthens its wash and icon).
    var activeCommentID: String? {
        didSet { if activeCommentID != oldValue { textView?.needsDisplay = true } }
    }
    /// Comment ID transiently dismissed by an outside left-mouse-down event, so clicking the same icon
    /// or washed words toggles it closed instead of immediately reopening on the same click.
    var transientClosedComment: (id: String, eventNumber: Int)?
    func wasTransientlyClosed(_ id: String, by eventNumber: Int) -> Bool {
        guard let closed = transientClosedComment, closed.id == id, closed.eventNumber == eventNumber else { return false }
        transientClosedComment = nil
        return true
    }
    static let commentUndoActionNames: Set<String> = ["Add Comment", "Reply to Comment", "Resolve Comment"]
    var canUndoWhileReading: Bool {
        guard let undo = textView?.undoManager, undo.canUndo else { return false }
        return Self.commentUndoActionNames.contains(undo.undoActionName)
    }
    var canRedoWhileReading: Bool {
        guard let undo = textView?.undoManager, undo.canRedo else { return false }
        return Self.commentUndoActionNames.contains(undo.redoActionName)
    }
    func updateCanComment() {
        let next = canCommentSelection
        if canComment != next { canComment = next }
    }
    func comment(id: String) -> DocumentComment? {
        documentComments.first { $0.id == id }
    }
    func refreshComments() {
        documentComments = kind == .markdown ? MarkdownComments.comments(in: rawText) : []
    }
    private var suppress = false
    fileprivate var userEditing = false
    var userMayEdit: Bool { allowEdit() && !suppress }
    func markUserEdit() {
        userEditing = true
    }

    /// Every change to the page's text comes through here first (see the coordinator's shouldChangeTextIn).
    func noteEdit(_ range: NSRange, added: Int) {
        (textView?.textContainer as? PageColumn)?.shiftSections(after: range, added: added)
        editsSinceRead += 1
        pendingEdit = MarkdownBridge.Edit(location: range.location, removed: range.length, added: added)
    }
    /// A find match: in the page's own text, or inside a table or callout.
    private enum Hit {
        case text(NSRange)
        /// A match inside a widget, and where the widget's attachment sits in the page's text.
        case widget(FindableWidget, Int, at: Int)
    }
    private var hits: [Hit] = []
    private(set) weak var textView: HBTextView?

    /// Set for files that aren't UTF-8. Saving would rewrite their bytes, so they open read-only.
    var lossy = false
    /// Undo entries recorded before a re-render carry the old zoom and theme; an undo on that manager then re-renders.
    private weak var staleUndoManager: UndoManager?

    /// JSON is shown re-indented, and non-UTF-8 text would be re-encoded: saving either would rewrite the file.
    var canToggleEditing: Bool { kind != .json && kind != .html && !lossy }
    var readOnlyReason: String? {
        if kind == .json { return "JSON opens read-only, so the file keeps its key order" }
        if kind == .html { return "HTML files open read-only to keep their source untouched" }
        if lossy { return "This file isn’t UTF-8, so Hashbrown opens it read-only to keep its bytes" }
        return nil
    }

    init() {
        widgets.page = self
        wordCountVisibilityToken = NotificationToken(NotificationCenter.default.addObserver(
            forName: AppState.wordCountVisibilityChanged, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.statsVisibilityChanged() }
        })
        spellCheckingToken = NotificationToken(NotificationCenter.default.addObserver(
            forName: AppState.spellCheckingChanged, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncSpellChecking() }
        })
    }

    func attach(_ textView: HBTextView) {
        self.textView = textView
        textView.page = self
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.layoutManager?.delegate = textView
        undoTokens = [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange].map { name in
            NotificationToken(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated { self?.undoApplied(note.object as? UndoManager) }
            })
        }
        widgetSelectionToken = NotificationToken(NotificationCenter.default.addObserver(
            forName: NSTextView.didChangeSelectionNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let editor = note.object as? NSTextView else { return }
            MainActor.assumeIsolated { self?.widgetSelectionDidChangeForStats(from: editor) }
        })
        rebuild()
    }

    private func undoApplied(_ manager: UndoManager?) {
        guard let manager, manager === staleUndoManager else { return }
        DispatchQueue.main.async { [weak self] in self?.rebuild(keepUndo: true) }
    }

    func load(text: String, filename: String?, url: URL?, carryingOptions: Bool = false) {
        fontPreview = nil
        if fileURL != url {
            loadPageOptions(for: url, carryingOptions: carryingOptions)
            showDiff = false
            diff = []
            headText = nil
            headBlocks = nil
            headRevision = nil
            localHistory = nil
            historyUnreadable = false
            selectedLocalID = nil
            tracked = false
            changes = [:]
            changeCount = 0
            removedBefore = []
            removedAtEnd = false
            repoRoot = nil
            showHistory = false
            showSpellingReview = false
            htmlSource = false
            foldedLines = []
            historyCommits = []
            historyRevision = nil
            selectedBase = nil
            loadedBase = nil
            reviewEdits = []
            localBase = nil
            lastDiskText = nil
            pendingHistory = LocalHistory()
            reloadNotice = nil
        }
        hasCommittedEdits = false
        activeCommentPopover?.close()
        activeCommentPopover = nil
        activeCommentID = nil
        rawText = text
        sourceText = text
        fileName = filename ?? url?.lastPathComponent
        fileURL = url
        baseURL = url?.deletingLastPathComponent()
        let prepared = FilePrep.prepare(data: Data(text.utf8), filename: filename ?? url?.lastPathComponent)
        kind = url == nil && filename == nil ? .markdown : prepared.kind
        if url == nil && (filename == nil || filename == "md") { kind = .markdown }
        highlight = prepared.highlight
        if !canToggleEditing { editing = false }
        blockStatsCache.removeAll()
        lastSourceSelection = nil
        clearSelectionStats()
        if kind == .markdown {
            observeVersion(text, origin: lastDiskText == nil ? .opened : .outside)
            document = MDDocument.parse(prepared.text)
            sourceText = text
            refreshComments()
        } else {
            rawText = prepared.text
            sourceText = prepared.text
            documentComments = []
            markStatsDirty()
        }
        jsonFields = kind == .json ? JSONField.fields(in: rawText) : []
        htmlHasStaticContent = kind != .html || HTMLFilePreview.hasVisibleContent(rawText)
        htmlHiddenNote = kind == .html ? HTMLFilePreview.hiddenNote(HTMLFilePreview.hidden(rawText)) : nil
        jsonProblem = kind == .json ? FilePrep.jsonProblem(rawText) : nil
        jsonFolds = kind == .json && jsonProblem == nil ? JSONFolds.find(in: rawText) : []
        foldedLines = foldedLines.filter { line in jsonFolds.contains { $0.openLine == line } }
        jsonKeyQuery = ""
        selectedJSONField = nil
        palette = nil
        rebuild()
        refreshHead()
    }

    /// A theme tried on this page alone (the palette's Change Theme, as the arrows move), or the one it had put back.
    func preview(_ trying: HBTheme) {
        var next = trying
        next.textFamily = theme.textFamily
        guard next != theme else { return }
        theme = next
        rebuild(keepUndo: true)
    }

    func setTheme(dark: Bool) { preview(AppState.shared.theme(dark: dark)) }

    func setEditing(_ on: Bool) {
        guard on != editing else { return }
        if on {
            guard canToggleEditing else { return }
            showHistory = false
            // Edits are made to the page as it is: the margin goes back to marking them against the last commit.
            releaseBase(evenIfShown: true)
        } else {
            showSpellingReview = false
            // Ends any cell or field edit first, so it's saved before the widgets are rebuilt read-only.
            textView?.window?.makeFirstResponder(textView)
        }
        editing = on
        // The text is the same either way, so the undo history stays.
        rebuild(keepUndo: true)
        if on { textView?.window?.makeFirstResponder(textView) }
    }

    /// Every edit path asks here: edits land only while Edit is on.
    func allowEdit() -> Bool { editing && pendingSourceEdit == nil }

    /// Re-renders the page from the document. `keepUndo` is for changes that leave the text as it was
    /// (zoom, theme), so the undo history survives them.
    func rebuild(keepUndo: Bool = false, spellCheckDelay: TimeInterval = 0) {
        Typography.$preview.withValue(fontPreview) {
            renderPage(keepUndo: keepUndo, spellCheckDelay: spellCheckDelay)
        }
    }

    private func renderPage(keepUndo: Bool, spellCheckDelay: TimeInterval) {
        let keepUndo = keepUndo && pendingSourceEdit == nil
        if pendingSourceEdit != nil {
            pendingSourceEdit?.cancel()
            pendingSourceEdit = nil
            pendingSourcePane?.colourMarkdown(theme: theme)
            pendingSourcePane = nil
            document = MDDocument.parse(rawText)
            refreshComments()
        }
        guard let textView else { return }
        let family = kind == .markdown ? (fontPreview?.text ?? pageOptions.fontFamily) : nil
        if theme.textFamily != family { theme.textFamily = family }
        suppress = true
        let selected = textView.selectedRange()
        // A source editor closes with the page, and what was typed in it stays, with its step, as Apply leaves it.
        sourceRuns = [:]
        widgets.editable = editing
        widgets.retire(from: textView)
        var rendered: NSAttributedString
        switch kind {
        case .markdown:
            rendered = PageRenderer.markdown(document, theme: theme, zoom: zoom, baseURL: baseURL, widgets: widgets)
        case .json:
            rendered = PageRenderer.plain(rawText, theme: theme, zoom: zoom, mono: true, language: "json", highlight: highlight)
        case .html:
            rendered = PageRenderer.plain(rawText, theme: theme, zoom: zoom, mono: true, language: "html", highlight: highlight)
        case .yaml:
            rendered = PageRenderer.plain(rawText, theme: theme, zoom: zoom, mono: true, language: "yaml", highlight: highlight)
        case .code(let language):
            rendered = PageRenderer.plain(rawText, theme: theme, zoom: zoom, mono: true, language: language, highlight: highlight)
        case .plain:
            rendered = PageRenderer.plain(rawText, theme: theme, zoom: zoom, mono: false, language: nil, highlight: false)
        case .csv:
            rendered = PageRenderer.plain(rawText, theme: theme, zoom: zoom, mono: true, language: nil, highlight: false)
        }
        let undo = textView.undoManager
        var sameText = textView.string.utf16.elementsEqual(rendered.string.utf16)
        if keepUndo, !sameText, kind == .markdown, let storage = textView.textStorage,
           let aligned = shown.keepingEmptyLines(in: rendered, matching: storage, theme: theme, zoom: zoom) {
            rendered = aligned
            sameText = true
        }
        undo?.disableUndoRegistration()
        textView.textStorage?.setAttributedString(kind == .markdown ? historyDisplay(rendered) : rendered)
        undo?.enableUndoRegistration()
        shown = kind == .markdown ? MarkdownBridge.shown(in: textView.textStorage ?? rendered) : MarkdownBridge.Shown()
        textView.tagsChanged()
        textView.foldedRanges = kind == .json ? hiddenRanges : []
        pendingEdit = nil
        editsSinceRead = 0
        if keepUndo && sameText {
            if undo?.canUndo == true || undo?.canRedo == true {
                staleUndoManager = undo
            }
        } else if keepUndo, let undo, let storage = textView.textStorage {
            // New text from a table or diagram step, or undoing one. Typing steps name ranges in the text just
            // replaced, so they go; table and diagram steps restore whole files and stay. Never while an undo or
            // redo is running: changing the history it's working through sends it round in circles.
            if undo.isUndoing || undo.isRedoing {
                DispatchQueue.main.async { undo.removeAllActions(withTarget: storage) }
            } else {
                undo.removeAllActions(withTarget: storage)
            }
            staleUndoManager = nil
        } else {
            undo?.removeAllActions()
            staleUndoManager = nil
            // With the history gone, no block of an earlier page can come back: only this document's are kept.
            // Kept from every reload, 500 reloads of an 80 KB page held 251,001 blocks, and every key copied them.
            archive = Dictionary(document.blocks.map { ($0.id.uuidString, $0) }, uniquingKeysWith: { _, last in last })
        }
        textView.isEditable = editing
        textView.allowsUndo = editing || kind == .markdown
        textView.setSpellChecking(continuousSpellCheckingWanted, delay: spellCheckDelay)
        textView.backgroundColor = theme.paper
        textView.insertionPointColor = theme.accent
        textView.selectedTextAttributes = [
            .backgroundColor: theme.selection,
            .foregroundColor: theme.ink
        ]
        textView.linkTextAttributes = [
            .foregroundColor: theme.link,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand
        ]
        textView.typingAttributes = readableTypingAttributes()
        refreshCover(force: true)
        refreshLayout()
        let maxLoc = (textView.string as NSString).length
        let safeLoc = textView.skipHiddenCommentMarkersForward(from: min(selected.location, maxLoc))
        textView.setSelectedRange(NSRange(location: safeLoc, length: 0))
        clearSelectionStats()
        let extra: CGFloat = AppState.shared.spaceBelow ? 360 : 48
        textView.enclosingScrollView?.contentInsets.bottom = extra
        textView.enclosingScrollView?.backgroundColor = theme.paper
        suppress = false
        updateCanComment()
        if !query.isEmpty { refreshFind() }
        markLinks()
    }

    private func refreshLayout(ranges: [UUID: NSRange]? = nil) {
        guard let textView else { return }
        let style = Typography.current
        let prose = kind == .markdown || kind == .plain
        let numbered = kind == .json || (editing && style.lineNumbers != .off)
        lineStarts = numbered ? JSONFolds.lineStarts(in: textView.string) : []
        sourceLines = numbered && kind == .markdown ? markdownLineNumbers(ranges: ranges, view: textView) : []
        textView.measure = prose ? (editing ? style.editingWidth : style.readingWidth) * zoom : nil
        textView.invalidateTextContainerOrigin()
        if let container = textView.textContainer as? PageColumn {
            container.indent(self, enabled: kind == .markdown && style.indentSections)
        }
        textView.needsDisplay = true
    }

    func textDidChange() {
        guard userEditing, !suppress, let textView else { return }
        userEditing = false
        guard allowEdit() else { return }
        var ranges: [UUID: NSRange]?
        switch kind {
        case .markdown:
            textView.lookForTags(in: editsSinceRead == 1 ? pendingEdit.map { NSRange(location: $0.location, length: $0.added) } : nil)
            let edit = editsSinceRead == 1 && !readsWholePage ? pendingEdit : nil
            pendingEdit = nil
            editsSinceRead = 0
            let definitions = document.definitions
            document = MarkdownBridge.document(from: textView.textStorage ?? NSAttributedString(), previous: document, shown: &shown, edit: edit, archive: archive)
            if document.definitions != definitions { follow(document.definitions) }
            let file = MarkdownSerializer.documentTextAndRanges(document)
            rawText = file.text
            ranges = file.ranges
            let hadCommentSpans = !textView.commentSpans.isEmpty
            if !documentComments.isEmpty {
                textView.refreshCommentSpans()
            } else if hadCommentSpans {
                textView.commentSpans = []
            }
            if hadCommentSpans || !textView.commentSpans.isEmpty {
                textView.needsDisplay = true
            }
        default:
            rawText = textView.string
            markStatsDirty()
        }
        sourceText = rawText
        commit(rawText)
        if Typography.current.covers != .hidden { refreshCover() }
        if !lineStarts.isEmpty || Typography.current.indentSections { refreshLayout(ranges: ranges) }
        if !query.isEmpty { refreshFind() }
        // The block the caret is in may have just become a heading or a list.
        updateSlash()
        selectionDidChangeForStats()
        let style = kind == .markdown ? currentStyle : nil
        if format.style != style { format.style = style }
        textView.lastCheckedVisibleRange = NSRange(location: 0, length: 0)
        if continuousSpellCheckingWanted {
            if !SpellService.shared.isReady {
                textView.observeSpellServiceReady()
                SpellService.shared.nudgeIfNotReady()
            } else if SpellService.shared.isRecentlyCold {
                textView.scheduleRecentlyColdRecheck(around: textView.selectedRange(), delay: 0.7)
            }
        }
    }

    /// Hands the edited text to the document and marks the window edited. The text goes to the document's
    /// contents, not through SwiftUI's binding, which would add an undo step of its own between keystrokes
    /// (see DocumentContents).
    private func commit(_ text: String) {
        hasCommittedEdits = true
        let undo = textView?.undoManager
        onCommit?(text)
        // The document counts an undo or redo itself. Counting it again as a new change cancels the undo out, so
        // autosave took the file, which still had the undone text, for current and never wrote it again.
        guard undo?.isUndoing != true, undo?.isRedoing != true else { return }
        windowDocument?.updateChangeCount(.changeDone)
    }

    /// A definition's new address is where its links by reference go, in the document and on the page, at once.
    private func follow(_ definitions: [String: String]) {
        document.blocks = MarkdownParser.following(definitions, in: document.blocks)
        guard let storage = textView?.textStorage else { return }
        var renewed: [ObjectIdentifier: ReferenceMark] = [:]
        storage.enumerateAttribute(HBKey.reference, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let mark = value as? ReferenceMark, mark.wiki == nil,
                  let url = definitions[mark.key], url != mark.url else { return }
            let new = renewed[ObjectIdentifier(mark)] ?? ReferenceMark(label: mark.label, words: mark.words, written: mark.written, url: url)
            renewed[ObjectIdentifier(mark)] = new
            storage.addAttributes([.link: url, HBKey.reference: new], range: range)
        }
    }

    /// The document behind this page's window.
    var windowDocument: NSDocument? {
        textView?.window.flatMap { NSDocumentController.shared.document(for: $0) }
    }

    /// Tables, diagrams, and comments change the document directly, so their undo steps are recorded here.
    private func registerUndo(restoring old: String, name: String, isolateGroup: Bool = false) {
        guard let undo = textView?.undoManager else { return }
        let isolate = isolateGroup && undo.groupsByEvent && undo.groupingLevel == 0 && !undo.isUndoing && !undo.isRedoing
        if isolate {
            undo.groupsByEvent = false
            undo.beginUndoGrouping()
        }
        undo.registerUndo(withTarget: self) { page in
            MainActor.assumeIsolated { page.restore(old, name: name) }
        }
        undo.setActionName(name)
        if isolate {
            undo.endUndoGrouping()
            undo.groupsByEvent = true
        }
    }

    private func restore(_ text: String, name: String) {
        let current = rawText
        rawText = text
        sourceText = text
        document = MDDocument.parse(text)
        refreshComments()
        commit(text)
        rebuild(keepUndo: true)
        registerUndo(restoring: current, name: name)
    }

    /// Applies a full-document edit (comments or version restore) in reading or Edit mode, marking the window
    /// edited and registering one undo step that restores the exact previous bytes.
    func applyDocumentEdit(_ updated: String, name: String) {
        guard kind == .markdown, !lossy, updated != rawText else { return }
        let old = rawText
        rawText = updated
        sourceText = updated
        document = MDDocument.parse(updated)
        refreshComments()
        commit(updated)
        rebuild(keepUndo: true)
        registerUndo(restoring: old, name: name, isolateGroup: true)
    }

    func replaceTable(id: UUID, align: [Align], header: [MDCell], rows: [[MDCell]]) {
        guard allowEdit() else { return }
        let old = rawText
        document.blocks = document.blocks.map { block in
            guard block.id == id else { return block }
            return .table(id: id, align: align, header: header, rows: rows)
        }
        publish()
        relayoutAttachments()
        registerUndo(restoring: old, name: "Edit Table")
    }

    /// A keystroke in a table's cell or a callout's body. The document takes it at once, so Save, Close,
    /// Quit and Revert all find it there and the window says Edited: kept in the field until the field was
    /// left, it was lost by a save with the caret still in the cell. The page isn't drawn again under the
    /// field, and a run of typing in one field is one step to undo (`startsRun` is its first keystroke).
    func typed(_ block: MDBlock, name: String, startsRun: Bool) {
        guard allowEdit() else { return }
        let old = rawText
        document.blocks = document.blocks.map { $0.id == block.id ? block : $0 }
        publish()
        if startsRun { registerUndo(restoring: old, name: name) }
    }

    /// The undo step each open source editor's typing began, by block.
    private var sourceRuns: [UUID: NSObject] = [:]

    /// A keystroke in an HTML block's or a diagram's source editor, before Apply. As with a cell (`typed`), the
    /// document takes the source as typed, so Save, Close, Quit, autosave and Revert find it and the window says
    /// Edited. The first keystroke begins the edit's one undo step: Apply keeps it, Cancel takes it out.
    func typedSource(_ block: MDBlock, name: String) {
        guard allowEdit() else { return }
        let old = rawText
        document.blocks = swapping(block.id, for: [block], in: document.blocks)
        publish()
        // The block draws what's typed, so Find counts it, as it does typing on the page.
        if !query.isEmpty { refreshFind() }
        guard sourceRuns[block.id] == nil, let undo = textView?.undoManager else { return }
        let run = NSObject()
        sourceRuns[block.id] = run
        // The step's own target, so Cancel can take out this step and no other; the step keeps it alive.
        undo.registerUndo(withTarget: run) { [weak self] _ in
            MainActor.assumeIsolated { withExtendedLifetime(run) { self?.restore(old, name: name) } }
        }
        undo.setActionName(name)
    }

    /// Cancel in a source editor: the block as it was before the editor opened, and no undo step. The window
    /// stays Edited, so the next save or autosave writes it over any typing an autosave already wrote.
    func cancelSource(_ block: MDBlock) {
        guard let run = sourceRuns.removeValue(forKey: block.id) else { return }
        document.blocks = swapping(block.id, for: [block], in: document.blocks)
        publish()
        textView?.undoManager?.removeAllActions(withTarget: run)
    }

    /// `blocks` with the block `id` swapped for `new`, inside quotes too.
    private func swapping(_ id: UUID, for new: [MDBlock], in blocks: [MDBlock]) -> [MDBlock] {
        blocks.flatMap { block -> [MDBlock] in
            if block.id == id { return new }
            if case .quote(let quote, let inner) = block { return [.quote(id: quote, blocks: swapping(id, for: new, in: inner))] }
            return [block]
        }
    }

    /// Opens a link from the page, a table, or a callout. `#anchors` scroll to the matching heading.
    /// A footnote's reference goes to its definition; the definition's label, back to the first reference.
    @discardableResult
    func revealFootnote(_ label: String, definition: Bool) -> Bool {
        guard let textView, let storage = textView.textStorage else { return false }
        var found: NSRange?
        storage.enumerateAttribute(HBKey.footnote, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard let note = value as? FootnoteMark, note.label == label, note.definition == definition else { return }
            found = range
            stop.pointee = true
        }
        guard let found else { return false }
        let line = (storage.string as NSString).lineRange(for: found)
        textView.scrollRangeToVisible(line)
        flash(found)
        return true
    }

    // A terminal may run a script handed to it as a document, even via a symlink.
    private func shouldReveal(_ url: URL) -> Bool {
        func runnable(_ type: UTType?) -> Bool {
            guard let type else { return false }
            return type.conforms(to: .script) || type.conforms(to: .executable)
                || type.identifier == "com.apple.terminal.settings"
        }
        if runnable(UTType(filenameExtension: url.pathExtension)) { return true }
        let target = url.resolvingSymlinksInPath()
        let type = (try? target.resourceValues(forKeys: [.contentTypeKey]).contentType)
            ?? UTType(filenameExtension: target.pathExtension)
        if let type, !type.isDynamic { return runnable(type) }
        // Only fall back to permissions for unknown types. Documents can carry the execute bit.
        return !FilePrep.detect(filename: target.lastPathComponent).isMarkdown
            && FileManager.default.isExecutableFile(atPath: target.path)
    }

    @discardableResult
    func open(_ link: Any) -> Bool {
        if let path = link as? Links.FilePath {
            guard let (url, anchor) = path.file(relativeTo: baseURL, repoRoot: repoRoot) else { return false }
            if shouldReveal(url) {
                revealFile(url)
            } else if FilePrep.detect(filename: url.lastPathComponent).isMarkdown, let openFile {
                openFile(url, anchor, true)
            } else {
                handOff(url)
            }
            return true
        }
        if let text = (link as? String) ?? (link as? URL)?.relativeString.removingPercentEncoding, let wiki = WikiLink(text) {
            openWiki(wiki)
            return true
        }
        if let target = link as? String, target.hasPrefix("footnote:") || target.hasPrefix("footnote-back:"), let colon = target.firstIndex(of: ":") {
            return revealFootnote(String(target[target.index(after: colon)...]), definition: target.hasPrefix("footnote:"))
        }
        // A line: `#L12` here, or `notes.md:120` / `notes.md#L120` in a Markdown file, which opens there.
        if let text = (link as? String) ?? (link as? URL).map(\.relativeString), let lined = LinkCheck.lineTarget(text) {
            if lined.path.isEmpty {
                scrollToLine(lined.line)
                return true
            }
            if let url = Links.resolve(lined.path, base: baseURL), url.isFileURL, FileManager.default.fileExists(atPath: url.path) {
                if FilePrep.detect(filename: url.lastPathComponent).isMarkdown, let openFile {
                    openFile(url, .line(lined.line), NSApp.currentEvent?.modifierFlags.contains(.command) == true)
                } else {
                    // Another kind of file opens in its own app, which can't be told the line: the file, without `:120`.
                    shouldReveal(url) ? revealFile(url) : handOff(url)
                }
                return true
            }
        }
        if let anchor = link as? String, anchor.hasPrefix("#") {
            scrollToHeading(String(anchor.dropFirst()))
            return true
        }
        guard let url = Links.resolve(link, base: baseURL) else { return false }
        // Another Markdown file opens here, at the section the link names, as a click in the sidebar would.
        // Anything else goes to the app that opens it.
        if url.isFileURL, FilePrep.detect(filename: url.lastPathComponent).isMarkdown, FileManager.default.fileExists(atPath: url.path), let openFile {
            let text = (link as? String) ?? (link as? URL)?.relativeString ?? ""
            let anchor = text.firstIndex(of: "#").map { String(text[text.index(after: $0)...]) }.flatMap { $0.isEmpty ? nil : Anchor.heading($0) }
            openFile(url, anchor, NSApp.currentEvent?.modifierFlags.contains(.command) == true)
            return true
        }
        if url.isFileURL, !FileManager.default.fileExists(atPath: url.path) {
            sayMissing(url)
            return true
        }
        url.isFileURL && shouldReveal(url) ? revealFile(url) : handOff(url)
        return true
    }

    /// Scrolls to the heading an anchor names, by GitHub's rule for anchors, and flashes it.
    func scrollToHeading(_ anchor: String) {
        let anchor = LinkCheck.slug(anchor.removingPercentEncoding ?? anchor)
        guard let target = HeadingOutline.targets(in: document, includingNested: true)
            .first(where: { $0.heading.anchor == anchor }) else { return }
        if headings.contains(where: { $0.id == target.block }) {
            jumpToHeading(target.block)
        } else if let range = shown.order.first(where: { $0.id == target.block.uuidString })?.range {
            textView?.scrollRangeToVisible(range)
            flash(range)
        }
    }

    /// Scrolls to a line of the file (counting from 1) and flashes it. On a Markdown page, that's the block the line
    /// is in (or the next one, for a blank line between blocks), as many lines into it as the line is into its
    /// source: a list item or a line of code lands on itself. Other pages show their text line for line.
    func scrollToLine(_ line: Int) {
        guard let textView, line > 0 else { return }
        let page = textView.string as NSString
        /// Where the `count`-th line after `start` begins, never past `end`.
        func advance(_ text: NSString, from start: Int, lines count: Int, end: Int) -> Int {
            var offset = start, passed = 0
            while passed < count, offset < end {
                let character = text.character(at: offset)
                if character == 10 || character == 0x2028 { passed += 1 }
                offset += 1
            }
            return offset
        }
        var target: NSRange
        if kind == .markdown {
            let source = MarkdownSerializer.serializeDocument(document) as NSString
            let offset = advance(source, from: 0, lines: line - 1, end: source.length)
            let blocks = MarkdownSerializer.sourceRanges(document)
            guard let (id, range) = blocks.filter({ NSMaxRange($0.value) > offset }).min(by: { $0.value.location < $1.value.location }),
                  let shownRange = shown.order.first(where: { $0.id == id.uuidString })?.range else { return }
            let into = offset > range.location ? source.substring(with: NSRange(location: range.location, length: offset - range.location)).utf16.filter { $0 == 10 }.count : 0
            let start = advance(page, from: shownRange.location, lines: into, end: max(shownRange.location, NSMaxRange(shownRange) - 1))
            target = NSIntersectionRange(page.lineRange(for: NSRange(location: start, length: 0)), shownRange)
            if target.length == 0 { target = NSRange(location: shownRange.location, length: min(shownRange.length, 1)) }
        } else {
            target = page.lineRange(for: NSRange(location: advance(page, from: 0, lines: line - 1, end: page.length), length: 0))
        }
        unfold(containing: target)
        textView.scrollRangeToVisible(target)
        flash(target)
    }

    func jumpToHeading(_ id: UUID) {
        guard let textView, let range = shown.order.first(where: { $0.id == id.uuidString })?.range else { return }
        textView.scrollRangeToVisible(range)
        jumpedHeading = id
        currentHeading = id
        flash(range)
    }

    func headings(matching query: String) -> [HeadingEntry] {
        headings.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
    }

    var hasLinkableHeading: Bool { headings.contains { !LinkCheck.slug($0.title).isEmpty } }

    func headingLines() -> [UUID: Int] {
        let source = MarkdownSerializer.serializeDocument(document) as NSString
        let ranges = MarkdownSerializer.sourceRanges(document)
        var lines: [UUID: Int] = [:]
        var offset = 0
        var line = 1
        for heading in headings {
            guard let position = ranges[heading.id]?.location else { continue }
            while offset < min(position, source.length) {
                if source.character(at: offset) == 10 { line += 1 }
                offset += 1
            }
            lines[heading.id] = line
        }
        return lines
    }

    func updateCurrentHeading() {
        guard kind == .markdown, let textView, !headings.isEmpty else { return }
        if let jumpedHeading,
           let range = shown.order.first(where: { $0.id == jumpedHeading.uuidString })?.range,
           let layout = textView.layoutManager, let container = textView.textContainer {
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
                .offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
            if NSIntersectsRect(rect, textView.visibleRect) { return }
        }
        jumpedHeading = nil
        let point = NSPoint(x: textView.textContainerOrigin.x + 12, y: textView.visibleRect.minY + 24)
        let position = textView.characterIndexForInsertion(at: point)
        let ids = Set(headings.map { $0.id.uuidString })
        let active = shown.order.last { ids.contains($0.id) && $0.range.location <= position }
        let id = active.flatMap { UUID(uuidString: $0.id) } ?? headings.first?.id
        if currentHeading != id { currentHeading = id }
    }

    /// Copies a rendered heading's section or a table from the file text, including its original spelling.
    @discardableResult
    func copyMarkdown(block id: UUID, section: Bool, to board: NSPasteboard = .general) -> String? {
        guard let index = document.blocks.firstIndex(where: { $0.id == id }) else { return nil }
        let block = document.blocks[index]
        if section {
            guard case .heading(_, let level, _) = block else { return nil }
            let ranges = MarkdownSerializer.sourceRanges(document)
            guard let start = ranges[id]?.location else { return nil }
            let next = document.blocks[(index + 1)...].first { candidate in
                if case .heading(_, let otherLevel, _) = candidate { return otherLevel <= level }
                return false
            }
            let file = MarkdownSerializer.serializeDocument(document) as NSString
            let end = next.flatMap { ranges[$0.id]?.location } ?? file.length
            guard end >= start else { return nil }
            let raw = file.substring(with: NSRange(location: start, length: end - start))
            let text = MarkdownComments.strippingComments(from: raw)
            board.clearContents()
            board.setString(text, forType: .string)
            return text
        }
        guard case .table = block else { return nil }
        let file = MarkdownSerializer.serializeDocument(document) as NSString
        guard let range = MarkdownSerializer.sourceRanges(document)[id] else { return nil }
        let text = MarkdownComments.strippingComments(from: file.substring(with: range))
        board.clearContents()
        board.setString(text, forType: .string)
        return text
    }

    /// The top-level blocks the selection touches, in order (the caret's own block when nothing is selected).
    private func selectedBlocks() -> [(id: UUID, range: NSRange)] {
        guard let textView else { return [] }
        let selection = textView.selectedRange()
        return shown.order.compactMap { entry in
            guard let id = UUID(uuidString: entry.id) else { return nil }
            let touched = selection.length == 0
                ? NSLocationInRange(selection.location, NSRange(location: entry.range.location, length: entry.range.length + 1))
                : NSIntersectionRange(entry.range, selection).length > 0
            return touched ? (id, entry.range) : nil
        }
    }

    /// Edit → Copy as Markdown: the selection as Markdown. The blocks it covers, as the file has them; inside one
    /// paragraph or heading, the words selected, with their styles and links.
    func selectionMarkdown() -> String? {
        guard kind == .markdown, let textView, let storage = textView.textStorage, textView.selectedRange().length > 0 else { return nil }
        let selection = textView.selectedRange()
        let blocks = selectedBlocks()
        if blocks.count == 1, let only = blocks.first, NSIntersectionRange(only.range, selection) != only.range,
           let block = document.blocks.first(where: { $0.id == only.id }) {
            switch block {
            case .paragraph, .heading:
                let inlines = MarkdownBridge.inlines(storage, range: NSIntersectionRange(only.range, selection))
                let raw = MarkdownSerializer.serialize([.paragraph(id: UUID(), inlines: inlines)]).trimmingCharacters(in: .newlines)
                return MarkdownComments.strippingComments(from: raw)
            default: break
            }
        }
        let ranges = MarkdownSerializer.sourceRanges(document)
        guard let first = blocks.first.flatMap({ ranges[$0.id] }), let last = blocks.last.flatMap({ ranges[$0.id] }) else { return nil }
        let raw = (MarkdownSerializer.serializeDocument(document) as NSString).substring(with: NSRange(location: first.location, length: NSMaxRange(last) - first.location))
        return MarkdownComments.strippingComments(from: raw)
    }

    /// What's selected, cut at its ends: a block it holds whole is the document's own, one it cuts is read from the part.
    private func selectionBlocks(_ selected: NSAttributedString) -> [MDBlock] {
        var shown = shown
        return MarkdownBridge.document(from: selected, previous: document, shown: &shown, archive: archive).visibleBlocks
    }

    /// Words selected inside one line of one block, which are copied as words and not as that block.
    private var selectionIsWords: Bool {
        guard let textView, let storage = textView.textStorage else { return false }
        let selection = textView.selectedRange()
        guard selection.length > 0, let block = selectedBlocks().first, NSIntersectionRange(block.range, selection) != block.range,
              !(storage.string as NSString).substring(with: selection).contains("\n") else { return false }
        let attrs = storage.attributes(at: selection.location, effectiveRange: nil)
        return attrs[HBKey.marker] == nil && ["paragraph", "heading", "list"].contains(attrs[HBKey.kind] as? String)
    }

    /// The selection for other apps (`HTMLExporter.fragment`), and as Markdown for a page to paste as blocks. Words
    /// have no Markdown here: a page pastes them into the line at the caret.
    func selectionForPasting(_ selected: NSAttributedString) -> (html: String, markdown: String?) {
        if selectionIsWords {
            let heading = selected.attribute(HBKey.kind, at: 0, effectiveRange: nil) as? String == "heading"
            let words = MarkdownBridge.inlines(selected, range: NSRange(location: 0, length: selected.length), heading: heading)
            return (HTMLExporter.fragment(words: words, beside: fileURL), nil)
        }
        let blocks = selectionBlocks(selected)
        let markdown = MarkdownSerializer.serialize(MarkdownParser.spellingOutReferences(in: blocks))
        return (HTMLExporter.fragment(blocks, beside: fileURL), MarkdownComments.strippingComments(from: markdown))
    }

    /// The Markdown of a table, diagram or other view on the page, for a copy as plain text.
    func markdown(ofWidget id: String) -> String? {
        (document.blocks.first { $0.id.uuidString == id } ?? archive[id]).map {
            MarkdownSerializer.serialize([$0]).trimmingCharacters(in: .newlines)
        }
    }

    /// Edit → Copy Location: where the selection is, for a coding agent: `docs/notes.md:7-8 — Set up`. The path is
    /// from the sidebar folder the file is in (the whole path when none holds it), the lines are the file's as the
    /// page has it now (its blocks' lines), and the section is the heading at or above it.
    func selectionLocation() -> String? {
        guard kind == .markdown, let fileURL, case let blocks = selectedBlocks(), let first = blocks.first, let last = blocks.last else { return nil }
        let source = MarkdownSerializer.serializeDocument(document) as NSString
        let ranges = MarkdownSerializer.sourceRanges(document)
        func line(at offset: Int) -> Int {
            var count = 1
            for index in 0..<min(offset, source.length) where source.character(at: index) == 10 { count += 1 }
            return count
        }
        guard let start = ranges[first.id], let end = ranges[last.id] else { return nil }
        let lines = (line(at: start.location), line(at: max(start.location, NSMaxRange(end) - 1)))
        let folder = workspaceFolders.first { fileURL.path.hasPrefix($0.path + "/") }
        let path = folder.map { String(fileURL.path.dropFirst($0.path.count + 1)) } ?? fileURL.path
        let index = document.blocks.firstIndex { $0.id == first.id } ?? 0
        let section = document.blocks[...index].last { if case .heading = $0 { return true }; return false }
        var location = path + ":" + (lines.0 == lines.1 ? "\(lines.0)" : "\(lines.0)-\(lines.1)")
        if case .heading(_, _, let inlines)? = section { location += " — " + inlines.plain }
        return location
    }

    /// Puts one of the above, or the file's path, on the clipboard.
    @discardableResult
    func copy(_ text: String?, to board: NSPasteboard = .general) -> Bool {
        guard let text, !text.isEmpty else { return false }
        board.clearContents()
        board.setString(text, forType: .string)
        return true
    }

    func replaceCode(id: UUID, language: String?, text: String) {
        guard allowEdit() else { return }
        let old = rawText
        document.blocks = document.blocks.map { block in
            guard block.id == id else { return block }
            return .code(id: id, language: language, text: text)
        }
        publish()
        // Typed in its editor, the edit has its undo step already (`typedSource`).
        let typed = sourceRuns.removeValue(forKey: id) != nil
        rebuild(keepUndo: true)
        if !typed { registerUndo(restoring: old, name: "Edit Diagram") }
    }

    /// An HTML block's source, edited under its drawing and applied: one step Undo takes back. What was typed
    /// is read as it would be in the file. Usually that's the same block of HTML with new source, and only its
    /// lines change; if it's no longer one block of HTML, it becomes whatever Markdown it is.
    func replaceHTML(id: UUID, source: String) {
        guard allowEdit() else { return }
        let old = rawText
        var parsed = MarkdownParser.parse(source, definitions: document.definitions)
        if parsed.count == 1, case .html(_, let text) = parsed[0] { parsed = [.html(id: id, source: text)] }
        // An HTML block in a quote is edited where it is.
        document.blocks = swapping(id, for: parsed, in: document.blocks)
        publish()
        // Typed in its editor, the edit has its undo step already (`typedSource`).
        let typed = sourceRuns.removeValue(forKey: id) != nil
        rebuild(keepUndo: true)
        if !typed { registerUndo(restoring: old, name: "Edit HTML") }
    }

    /// Puts a changed callout or formula in place of the one with its id, as a step Undo takes back.
    func replace(_ block: MDBlock, name: String) {
        guard allowEdit() else { return }
        let old = rawText
        document.blocks = document.blocks.map { $0.id == block.id ? block : $0 }
        publish()
        rebuild(keepUndo: true)
        registerUndo(restoring: old, name: name)
    }

    /// A click on a formula while editing: its LaTeX, to change.
    func editFormula(id: UUID, latex: String) {
        let alert = NSAlert()
        alert.messageText = "Edit the formula"
        alert.informativeText = "Written in LaTeX, as between $$ lines in the Markdown."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 380, height: 72))
        field.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        field.stringValue = latex
        field.setAccessibilityLabel("LaTeX")
        alert.accessoryView = field
        alert.addButton(withTitle: "Change")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn, field.stringValue != latex else { return }
        replace(.math(id: id, latex: field.stringValue), name: "Edit Formula")
    }

    /// How wide a table may break out to: the page, less a margin each side.
    var wideLimit: CGFloat {
        let width = textView?.bounds.width ?? 0
        return max(0, width - min(96, HBMetrics.pageMargin(width: width) * 1.5))
    }

    func relayoutAttachments() {
        textView?.layoutManager?.invalidateLayout(forCharacterRange: NSRange(location: 0, length: textView?.textStorage?.length ?? 0), actualCharacterRange: nil)
    }

    private func publish() {
        let file = MarkdownSerializer.documentTextAndRanges(document)
        rawText = file.text
        sourceText = rawText
        refreshComments()
        if !lineStarts.isEmpty { refreshLayout(ranges: file.ranges) }
        commit(rawText)
    }

    /// Runs an attribute-only change through the text view, so it lands in undo and is saved like typing.
    func restyle(_ range: NSRange, _ change: (NSTextStorage) -> Void) {
        guard editing, let textView, let storage = textView.textStorage, range.length > 0,
              textView.shouldChangeText(in: range, replacementString: nil) else { return }
        storage.beginEditing()
        change(storage)
        storage.endEditing()
        textView.didChangeText()
        selectionChanged()
    }

    var selection: NSRange { textView?.selectedRange() ?? NSRange(location: 0, length: 0) }

    func toggleTrait(_ trait: NSFontTraitMask) {
        func toggled(_ attrs: [NSAttributedString.Key: Any]) -> NSFont {
            let font = (attrs[.font] as? NSFont) ?? Typography.font(Typography.body(zoom), theme: theme)
            let wanted = MarkdownBridge.traits(attrs).symmetricDifference(trait)
            let kind = attrs[HBKey.kind] as? String
            let mono = kind == "code" || attrs[HBKey.code] as? Bool == true || (attrs[HBKey.fromTag] as? Int ?? 0) & TagEffect.mono != 0
            return Typography.font(font.pointSize, level: attrs[HBKey.level] as? Int ?? 0,
                                   bold: wanted.contains(.boldFontMask), italic: wanted.contains(.italicFontMask),
                                   code: mono, list: kind == "list", theme: theme)
        }
        let range = selection
        // With nothing selected the words typed next take it, as ⌘B before typing does in any other editor.
        if range.length == 0 {
            guard editing, kind == .markdown, let textView else { return }
            if case .code? = currentStyle { return }
            var attrs = textView.typingAttributes
            attrs[.font] = toggled(attrs)
            if trait == .boldFontMask { attrs[HBKey.strong] = nil }
            attrs[HBKey.armed] = range.location
            textView.typingAttributes = attrs
            return
        }
        restyle(range) { storage in
            storage.enumerateAttributes(in: range) { attrs, sub, _ in
                storage.addAttribute(.font, value: toggled(attrs), range: sub)
            }
            if trait == .boldFontMask { storage.removeAttribute(HBKey.strong, range: range) }
        }
    }

    func toggleStrike() {
        let range = selection
        restyle(range) { storage in
            let current = storage.attribute(.strikethroughStyle, at: range.location, effectiveRange: nil) as? Int ?? 0
            if current == 0 {
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            } else {
                storage.removeAttribute(.strikethroughStyle, range: range)
            }
        }
    }

    func toggleCode() {
        let range = selection
        var turnedOn = false
        restyle(range) { storage in
            let on = (storage.attribute(HBKey.code, at: range.location, effectiveRange: nil) as? Bool) == true
            storage.removeAttribute(HBKey.strong, range: range)
            if on {
                storage.removeAttribute(HBKey.code, range: range)
                storage.addAttribute(.font, value: Typography.font(Typography.body(zoom), theme: theme), range: range)
                storage.removeAttribute(.backgroundColor, range: range)
                storage.addAttribute(.foregroundColor, value: theme.ink, range: range)
            } else {
                turnedOn = true
                storage.addAttribute(HBKey.code, value: true, range: range)
                storage.addAttribute(.font, value: Typography.font(Typography.code(zoom), code: true), range: range)
                storage.addAttribute(.backgroundColor, value: theme.codeBackground, range: range)
                storage.addAttribute(.foregroundColor, value: theme.codeInk, range: range)
            }
        }
        if turnedOn {
            textView?.clearSpellingMarks(in: range)
        } else {
            textView?.checkSpelling(in: range)
        }
    }

    /// Makes the block the caret is in a heading (or, at 0, a paragraph), keeping its italics, code and bold.
    func setHeading(_ level: Int) {
        // A paragraph or heading is restyled where it is. An empty line, a list item or a code block isn't
        // text that can simply change size, so it's rebuilt as the new block (setStyle).
        guard let range = currentBlockRange(), range.length > 0, selection.length == 0 || NSMaxRange(selection) <= NSMaxRange(range),
              let storage = textView?.textStorage,
              let kind = storage.attribute(HBKey.kind, at: range.location, effectiveRange: nil) as? String,
              kind == "paragraph" || kind == "heading" else {
            setStyle(level == 0 ? .paragraph : .heading(level))
            return
        }
        restyle(range) { storage in
            applyHeading(level, to: storage, range: range, wasHeading: kind == "heading")
        }
    }

    private func applyHeading(_ level: Int, to storage: NSMutableAttributedString, range: NSRange, wasHeading: Bool) {
        let size = level == 0 ? Typography.body(zoom) : Typography.heading(level, zoom: zoom)
        storage.enumerateAttributes(in: range) { attrs, span, _ in
            let traits = MarkdownBridge.traits(attrs)
            // In a heading the weight is visual. Only explicitly bold words have a strong mark.
            let bold = wasHeading ? attrs[HBKey.strong] as? Bool == true : traits.contains(.boldFontMask)
            let code = attrs[HBKey.code] as? Bool == true
            let font = Typography.font(code ? size * 0.86 : size, level: level, bold: !code && (level > 0 || bold),
                                       italic: traits.contains(.italicFontMask), code: code, theme: theme)
            if !code && attrs[.link] == nil && attrs[HBKey.tag] == nil {
                storage.addAttribute(.foregroundColor, value: Typography.current.color(level, theme: theme), range: span)
            }
            storage.addAttribute(.font, value: font, range: span)
            if bold { storage.addAttribute(HBKey.strong, value: true, range: span) } else { storage.removeAttribute(HBKey.strong, range: span) }
        }
        storage.addAttribute(HBKey.kind, value: level == 0 ? "paragraph" : "heading", range: range)
        storage.addAttribute(HBKey.level, value: level, range: range)
    }

    /// Link (⌘K): a web address, a heading on this page, or a Markdown file from the window's folders, picked
    /// from the list or typed. With text selected it links the selection; without, it inserts the link, named
    /// after where it goes. With the caret in a link it shows where that goes, to change or remove.
    func makeLink() {
        guard editing, kind == .markdown, let textView, let storage = textView.textStorage else { return }
        var range = selection
        var current = ""
        // The whole link the caret is in or the selection starts in.
        let probe = min(range.location, max(storage.length - 1, 0))
        if storage.length > 0 {
            var whole = NSRange()
            for index in [probe, probe - 1] where index >= 0 && current.isEmpty {
                if let value = storage.attribute(.link, at: index, longestEffectiveRange: &whole, in: NSRange(location: 0, length: storage.length)) {
                    current = (value as? String) ?? (value as? URL)?.absoluteString ?? ""
                    if range.length == 0 { range = whole }
                }
            }
        }
        // Files as they'd be written in a link from here, then this page's headings.
        let files = linkTargets().filter { $0 != fileURL }.map { linkPath(to: $0) }
        let headings = HeadingOutline.targets(in: document).map { "#" + $0.heading.anchor }
        let alert = NSAlert()
        alert.messageText = current.isEmpty ? "Add a link" : "Edit the link"
        alert.informativeText = "Paste a web address, or start typing the name of a Markdown file in this window’s folders or a heading on this page."
        let field = NSComboBox(frame: NSRect(x: 0, y: 0, width: 380, height: 26))
        field.placeholderString = "https://, a file, or #heading"
        field.addItems(withObjectValues: files + headings)
        field.completes = true
        field.numberOfVisibleItems = 12
        field.stringValue = current
        field.setAccessibilityLabel("Link destination")
        alert.accessoryView = field
        alert.addButton(withTitle: current.isEmpty ? "Add Link" : "Change Link")
        alert.addButton(withTitle: "Cancel")
        if !current.isEmpty { alert.addButton(withTitle: "Remove Link") }
        alert.window.initialFirstResponder = field
        let answer = alert.runModal()
        guard answer != .alertSecondButtonReturn else { return }
        let target = answer == .alertThirdButtonReturn ? "" : field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty || !current.isEmpty else { return }
        textView.window?.makeFirstResponder(textView)
        if range.length > 0 {
            textView.setSelectedRange(range)
            link(selectionTo: target)
        } else {
            // Named after the file or heading it goes to; a web address is its own name.
            let path = target.hasPrefix("#") ? String(target.dropFirst()) : (target.removingPercentEncoding ?? target)
            let name = LinkCheck.isWeb(target) ? target : ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            insertLink(text: WikiLink(target)?.words ?? (name.isEmpty ? target : name), target: target)
        }
    }

    func clearFormatting() {
        let range = selection.length > 0 ? selection : (currentBlockRange() ?? selection)
        restyle(range) { storage in
            storage.addAttribute(.font, value: Typography.font(Typography.body(zoom), theme: theme), range: range)
            storage.addAttribute(.foregroundColor, value: theme.ink, range: range)
            storage.removeAttribute(HBKey.strong, range: range)
            storage.removeAttribute(.strikethroughStyle, range: range)
            storage.removeAttribute(.link, range: range)
            storage.removeAttribute(.underlineStyle, range: range)
            storage.removeAttribute(HBKey.code, range: range)
            storage.removeAttribute(.backgroundColor, range: range)
        }
        textView?.checkSpelling(in: range)
    }

    func readableTypingAttributes() -> [NSAttributedString.Key: Any] {
        [
            .font: Typography.font(Typography.body(zoom), theme: theme),
            .foregroundColor: theme.ink
        ]
    }

    func selectionChanged() {
        guard let textView else { return }
        if kind == .json { selectJSONField(at: textView.selectedRange().location) }
        else if !lineStarts.isEmpty && Typography.current.lineNumbers == .relative { textView.needsDisplay = true }
        updateSourceMarker()
        selectionDidChangeForStats()
        // Only when it changes: setting typing attributes ends undo's grouping of the word being typed.
        let typing = typingAttributes(proposed: textView.typingAttributes)
        if !NSDictionary(dictionary: typing).isEqual(to: textView.typingAttributes) { textView.typingAttributes = typing }
        let range = textView.selectedRange()
        updateCanComment()
        // While editing, the HTML tags of the element the caret is in show as typed.
        textView.showTags(at: editing && kind == .markdown ? range : nil)
        guard editing, kind == .markdown, let storage = textView.textStorage else {
            if format != FormatBarState() { format = FormatBarState() }
            return
        }
        var next = FormatBarState(style: currentStyle)
        if range.length > 0, range.location < storage.length {
            let attrs = storage.attributes(at: range.location, effectiveRange: nil)
            let heading = attrs[HBKey.kind] as? String == "heading"
            let traits = MarkdownBridge.traits(attrs)
            next.hasSelection = true
            // A heading's weight is the heading, not bold.
            next.bold = !heading && traits.contains(.boldFontMask)
            next.italic = traits.contains(.italicFontMask)
            next.strike = ((storage.attribute(.strikethroughStyle, at: range.location, effectiveRange: nil) as? Int) ?? 0) != 0
            next.code = (storage.attribute(HBKey.code, at: range.location, effectiveRange: nil) as? Bool) == true
        }
        if next != format { format = next }
    }

    func fieldFocused(inTable: Bool) {
        updateCanComment()
        guard editing else { return }
        var next = FormatBarState()
        next.inTable = inTable
        if next != format { format = next }
    }

    func selectJSONField(at position: Int) {
        selectedJSONField = jsonFields.indices.last { index in
            let field = jsonFields[index]
            return position >= field.keyRange.location && position < NSMaxRange(field.valueRange)
        }
    }

    func jumpToJSONField(_ direction: Int = 1) {
        guard let textView, !jsonMatches.isEmpty else { return }
        let current = selectedJSONField ?? (direction > 0 ? -1 : jsonFields.count)
        let target = direction > 0
            ? (jsonMatches.first { $0 > current } ?? jsonMatches[0])
            : (jsonMatches.last { $0 < current } ?? jsonMatches[jsonMatches.count - 1])
        selectedJSONField = target
        let range = jsonFields[target].keyRange
        unfold(containing: range)
        textView.scrollRangeToVisible(range)
        textView.setSelectedRange(range)
        flash(range)
    }

    @discardableResult
    func copyJSONField(pointer: Bool, to board: NSPasteboard = .general) -> String? {
        guard kind == .json, let selectedJSONField, jsonFields.indices.contains(selectedJSONField) else { return nil }
        let field = jsonFields[selectedJSONField]
        let text = pointer ? field.pointer : (rawText as NSString).substring(with: field.valueRange)
        board.clearContents()
        board.setString(text, forType: .string)
        return text
    }

    /// What typed text is styled as. It continues the text before the caret, unless that's a block break or
    /// a widget: text styled as a break is dropped when saving. Then it joins the block after the caret, or
    /// starts a new paragraph.
    func typingAttributes(proposed: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        guard let textView, let storage = textView.textStorage else { return proposed }
        func usable(_ attrs: [NSAttributedString.Key: Any]) -> Bool {
            (attrs[HBKey.sep] as? Bool) != true && attrs[.attachment] == nil
                && (attrs[HBKey.kind] as? String) != "widget" && attrs[HBKey.block] != nil
        }
        var fresh = readableTypingAttributes()
        fresh[HBKey.block] = UUID().uuidString
        fresh[HBKey.kind] = "paragraph"
        // A style picked for an empty line (Heading 2, say) waits there for the first character.
        if (proposed[HBKey.chosen] as? Bool) == true, caretOnEmptyLine { return proposed }
        // Bold or Italic picked with nothing selected waits at the caret, and no further.
        if (proposed[HBKey.armed] as? Int) == textView.selectedRange().location, textView.selectedRange().length == 0 { return proposed }
        // Text typed onto an emptied page is a paragraph, whatever was deleted to empty it.
        if storage.length == 0 || storage.string == "\n" { return fresh }
        let at = min(textView.selectedRange().location, storage.length)
        // Typing inside an image's alt text edits it; typing at either end is ordinary text.
        let insideImage = at > 0 && at < storage.length
            && storage.attribute(HBKey.image, at: at - 1, effectiveRange: nil).map { $0 as AnyObject }
                === storage.attribute(HBKey.image, at: at, effectiveRange: nil).map { $0 as AnyObject }
        // Typing inside an HTML tag that's showing edits the tag; typing at either end of it is ordinary text,
        // as is typing beside a hidden comment marker or after the line break or picture shown for a tag.
        let tagBefore = at > 0 ? storage.attribute(HBKey.tag, at: at - 1, effectiveRange: nil) as? InlineTagMark : nil
        let insideTag = tagBefore != nil && tagBefore?.neverShow != true && at < storage.length
            && tagBefore === storage.attribute(HBKey.tag, at: at, effectiveRange: nil) as? InlineTagMark
        // Typing inside Markdown the page shows as written edits it as written; typing at either end is ordinary text.
        let insideVerbatim = at > 0 && at < storage.length && storage.attribute(HBKey.verbatim, at: at - 1, effectiveRange: nil) != nil
            && storage.attribute(HBKey.verbatim, at: at, effectiveRange: nil) != nil
        func cleaned(_ attrs: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
            // The marker belongs to a list item's bullet or box, never to the words after it; nor does its gray.
            var result = attrs.filter {
                $0.key != HBKey.marker && $0.key != .attachment && (insideImage || $0.key != HBKey.image)
                    && $0.key != HBKey.shownForTag && $0.key != HBKey.emptyBlock
                    && (insideTag || $0.key != HBKey.tag) && (insideVerbatim || $0.key != HBKey.verbatim)
            }
            if attrs[HBKey.marker] != nil || (attrs[HBKey.tag] != nil && !insideTag) { result[.foregroundColor] = theme.ink }
            // Words typed beside a footnote's label are words, in the page's size, not part of the label.
            if result.removeValue(forKey: HBKey.footnote) != nil {
                result[.link] = nil
                result[.baselineOffset] = nil
                result[.font] = fresh[.font]
                result[.foregroundColor] = theme.ink
            }
            // Words typed after a link aren't part of it, so they don't keep its color and underline.
            if result[.link] == nil, result[.underlineStyle] != nil {
                result[.underlineStyle] = nil
                result[.foregroundColor] = theme.ink
            }
            return result
        }
        if usable(proposed) { return cleaned(proposed) }
        if at > 0 {
            let before = storage.attributes(at: at - 1, effectiveRange: nil)
            if usable(before) { return cleaned(before) }
        }
        if at < storage.length {
            let after = storage.attributes(at: at, effectiveRange: nil)
            if usable(after), (after[HBKey.marker] as? Int ?? 0) == 0 { return cleaned(after) }
        }
        return fresh
    }

    /// The block the caret is in; inside a quote, just the child it's in.
    func currentBlockRange() -> NSRange? {
        guard let textView, let storage = textView.textStorage, storage.length > 0 else { return nil }
        var location = min(textView.selectedRange().location, storage.length - 1)
        // A caret at the end of a block sits before the break that closes it; the block is the one before.
        if location > 0, (storage.attribute(HBKey.sep, at: location, effectiveRange: nil) as? Bool) == true { location -= 1 }
        func key(_ index: Int) -> [AnyHashable]? {
            let attrs = storage.attributes(at: index, effectiveRange: nil)
            if (attrs[HBKey.sep] as? Bool) == true { return nil }
            return [attrs[HBKey.block] as? String ?? "", attrs[HBKey.part] as? [Int] ?? []]
        }
        let id = key(location)
        var start = location
        var end = location + 1
        while start > 0, key(start - 1) == id { start -= 1 }
        while end < storage.length, key(end) == id { end += 1 }
        // A quote child's range starts with the break before it.
        while start < end, (storage.string as NSString).character(at: start) == 10, storage.attribute(HBKey.part, at: start, effectiveRange: nil) != nil {
            start += 1
        }
        return NSRange(location: start, length: end - start)
    }

    func handleNewline() -> Bool {
        guard kind == .markdown, let textView, let storage = textView.textStorage else { return false }
        guard editing else { return true }
        let range = textView.selectedRange()
        let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
        let kindHere = storage.length > 0 ? storage.attribute(HBKey.kind, at: min(range.location, storage.length - 1), effectiveRange: nil) as? String : nil
        let kindBefore = range.location > 0 ? storage.attribute(HBKey.kind, at: range.location - 1, effectiveRange: nil) as? String : nil
        if !shift, kindHere == "code" || kindBefore == "code", leaveCode(atEndOnly: true) { return true }
        if !shift, kindBefore == "list" || kindHere == "list" {
            return listReturn(range, storage: storage, textView: textView)
        }
        if !shift, typedBlock(at: range) { return true }
        if shift || kindHere == "code" {
            // A line break inside the block: the new character takes the attributes of the text around it.
            guard textView.shouldChangeText(in: range, replacementString: "\n") else { return true }
            storage.replaceCharacters(in: range, with: "\n")
            textView.didChangeText()
            textView.setSelectedRange(NSRange(location: range.location + 1, length: 0))
            return true
        }
        // A new paragraph: the rest of this block moves into it. The whole span is one change, so undo puts it back.
        var end = NSMaxRange(range)
        while end < storage.length, (storage.attribute(HBKey.sep, at: end, effectiveRange: nil) as? Bool) != true { end += 1 }
        let tailRange = NSRange(location: NSMaxRange(range), length: end - NSMaxRange(range))
        let replacement = NSMutableAttributedString(string: "\n", attributes: [
            HBKey.sep: true,
            HBKey.kind: "sep",
            .font: Typography.font(Typography.body(zoom), theme: theme),
            .foregroundColor: theme.ink
        ])
        let tail = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: tailRange))
        if tail.length > 0 {
            let whole = NSRange(location: 0, length: tail.length)
            tail.addAttribute(HBKey.block, value: UUID().uuidString, range: whole)
            tail.addAttribute(HBKey.kind, value: "paragraph", range: whole)
            if kindHere == "heading" {
                applyHeading(0, to: tail, range: whole, wasHeading: true)
                let body = PageRenderer.typing(level: 0, quote: false, theme: theme, zoom: zoom)
                if let paragraph = body[.paragraphStyle] { tail.addAttribute(.paragraphStyle, value: paragraph, range: whole) }
            }
        }
        replacement.append(tail)
        let changed = NSRange(location: range.location, length: range.length + tailRange.length)
        guard textView.shouldChangeText(in: changed, replacementString: replacement.string) else { return true }
        storage.replaceCharacters(in: changed, with: replacement)
        textView.didChangeText()
        textView.setSelectedRange(NSRange(location: range.location + 1, length: 0))
        return true
    }

    private func listReturn(_ range: NSRange, storage: NSTextStorage, textView: NSTextView) -> Bool {
        let text = storage.string as NSString
        let line = text.lineRange(for: NSRange(location: range.location, length: 0))
        let lineEnd = NSMaxRange(line) - (NSMaxRange(line) > line.location && text.character(at: NSMaxRange(line) - 1) == 10 ? 1 : 0)
        guard line.location < storage.length,
              (storage.attribute(HBKey.marker, at: line.location, effectiveRange: nil) as? Int ?? 0) > 0 else { return false }
        var prefix = NSRange(location: line.location, length: 0)
        _ = storage.attribute(HBKey.marker, at: line.location, longestEffectiveRange: &prefix, in: line)
        // Return inside the bullet or box itself does nothing.
        if range.location < NSMaxRange(prefix) { return true }
        let attrs = storage.attributes(at: line.location, effectiveRange: nil)
        let block = attrs[HBKey.block] as? String ?? UUID().uuidString
        let isLast = lineEnd >= storage.length || (storage.attribute(HBKey.sep, at: lineEnd, effectiveRange: nil) as? Bool) == true
        if NSMaxRange(prefix) >= lineEnd && isLast {
            // Return on an empty last item ends the list: the item goes, and a new paragraph starts.
            let start = line.location > 0 && text.character(at: line.location - 1) == 10 ? line.location - 1 : line.location
            let changed = NSRange(location: start, length: lineEnd - start)
            let sep = NSAttributedString(string: "\n", attributes: [
                HBKey.sep: true, HBKey.kind: "sep",
                .font: Typography.font(Typography.body(zoom), theme: theme), .foregroundColor: theme.ink
            ])
            guard textView.shouldChangeText(in: changed, replacementString: sep.string) else { return true }
            storage.replaceCharacters(in: changed, with: sep)
            textView.didChangeText()
            textView.setSelectedRange(NSRange(location: start + 1, length: 0))
            respaceList(around: start - 1)
            return true
        }
        let depth = attrs[HBKey.depth] as? Int ?? 0
        let ordered = attrs[HBKey.ordered] as? Bool ?? false
        let checked = (attrs[HBKey.checked] as? Int ?? -1) >= 0 ? 0 : -1
        let number = (Int(text.substring(with: prefix).trimmingCharacters(in: .whitespaces).dropLast()) ?? 0) + 1
        let insert = NSMutableAttributedString(attributedString: PageRenderer.innerBreak(theme: theme, zoom: zoom, block: block))
        let marker = PageRenderer.listPrefix(depth: depth, ordered: ordered, number: number, checked: checked, block: block, theme: theme, zoom: zoom)
        PageRenderer.hang(marker, after: marker.length)
        insert.append(marker)
        guard textView.shouldChangeText(in: range, replacementString: insert.string) else { return true }
        storage.replaceCharacters(in: range, with: insert)
        textView.didChangeText()
        textView.setSelectedRange(NSRange(location: range.location + insert.length, length: 0))
        textView.typingAttributes = [
            .font: Typography.font(Typography.body(zoom), list: true, theme: theme),
            .foregroundColor: theme.ink,
            .paragraphStyle: marker.attribute(.paragraphStyle, at: 0, effectiveRange: nil) ?? NSParagraphStyle.default,
            HBKey.block: block, HBKey.kind: "list", HBKey.depth: depth, HBKey.checked: checked, HBKey.ordered: ordered
        ]
        respaceList(around: range.location)
        return true
    }

    /// The gap under a block is its last line's spacing. After Return adds a list item or ends the list, a
    /// different line is last, so each line of the list gets its spacing again. Only how it looks changes.
    private func respaceList(around index: Int) {
        guard let storage = textView?.textStorage,
              let entry = shown.order.first(where: { $0.range.location <= index && index <= NSMaxRange($0.range) }),
              NSMaxRange(entry.range) <= storage.length, entry.range.length > 0,
              (storage.attribute(HBKey.kind, at: entry.range.location, effectiveRange: nil) as? String) == "list" else { return }
        let text = storage.string as NSString
        var at = entry.range.location
        storage.beginEditing()
        while at < NSMaxRange(entry.range) {
            let line = text.paragraphRange(for: NSRange(location: at, length: 0))
            let spacing = NSMaxRange(line) >= NSMaxRange(entry.range) ? 14 * zoom : 2
            storage.enumerateAttribute(.paragraphStyle, in: NSIntersectionRange(line, entry.range)) { value, range, _ in
                guard let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle, style.paragraphSpacing != spacing else { return }
                style.paragraphSpacing = spacing
                storage.addAttribute(.paragraphStyle, value: style, range: range)
            }
            at = NSMaxRange(line)
        }
        storage.endEditing()
    }

    /// Toggle Task: flips the box on the caret's line.
    func toggleTaskAtCaret() {
        guard let textView, let storage = textView.textStorage, storage.length > 0 else { return }
        let line = (storage.string as NSString).lineRange(for: NSRange(location: min(textView.selectedRange().location, storage.length - 1), length: 0))
        textView.toggleTask(atIndex: line.location)
    }

    /// Edit Diagram or HTML: opens the source of the diagram or HTML block at the caret, or just before it.
    func editSourceAtCaret() {
        guard let textView, let storage = textView.textStorage, editing else { return }
        let caret = textView.selectedRange().location
        for index in [caret, caret - 1] where index >= 0 && index < storage.length {
            let attachment = storage.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment
            let hosted = (attachment?.attachmentCell as? ViewCell)?.hosted
            if (hosted as? MermaidBlockView)?.openEditor() == true || (hosted as? HTMLBlockView)?.openEditor() == true { return }
        }
    }

    /// Hands the keyboard back to the page, with the caret just after a block.
    func focus(after block: UUID) {
        guard let textView, let storage = textView.textStorage else { return }
        var after = textView.selectedRange().location
        storage.enumerateAttribute(HBKey.block, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard (value as? String) == block.uuidString else { return }
            after = NSMaxRange(range)
            stop.pointee = true
        }
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: min(after, storage.length), length: 0))
    }

    static let zoomLimits: ClosedRange<CGFloat> = 0.65...2.6
    var zoomPercent: Int { Int((zoom * 100).rounded()) }

    func zoom(by factor: CGFloat, anchor: NSPoint?) {
        let next = min(Self.zoomLimits.upperBound, max(Self.zoomLimits.lowerBound, zoom * factor))
        guard abs(next - zoom) > 0.01 else { return }
        let index = anchor.flatMap { textView?.characterIndexForInsertion(at: $0) }
        zoom = next
        rebuild(keepUndo: true)
        if let index, let textView {
            textView.scrollRangeToVisible(NSRange(location: min(index, (textView.string as NSString).length), length: 0))
        }
    }

    func zoomReset() {
        zoom = 1
        rebuild(keepUndo: true)
    }

    func toggleSource() {
        guard kind == .markdown else { return }
        showSource.toggle()
        if showSource {
            showSpellingReview = false
            if showHistory {
                showHistory = false
                rebuild()
            }
            // The Markdown takes Compare's place as well (the window shows it first): that pane closes rather than
            // wait hidden, and an older version it compared with is let go.
            showDiff = false
            releaseBase()
            updateSourceMarker()
            sourceSelectionChanged(NSRange(location: 0, length: 0))
        } else {
            lastSourceSelection = nil
            selectionDidChangeForStats()
        }
    }

    /// Save each keystroke immediately. Only the rendered page and highlighting wait for a pause.
    func sourceEdited(_ text: String, from pane: SourceTextView? = nil) {
        guard editing else { return }
        rawText = text
        sourceText = text
        commit(text)
        let work = DispatchWorkItem { [weak self] in self?.finishSourceEdit() }
        pendingSourceEdit = work
        pendingSourcePane = pane
        guard pane != nil else { return finishSourceEdit() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func finishSourceEdit() {
        guard pendingSourceEdit != nil else { return }
        rebuild(spellCheckDelay: 0.12)
        if let selection = lastSourceSelection { sourceSelectionChanged(selection) }
    }

    func sourceSelectionChanged(_ selection: NSRange) {
        guard showSource else { return }
        sourceSelectionDidChangeForStats(selection)
        guard pendingSourceEdit == nil else { return }
        let ranges = MarkdownSerializer.sourceRanges(document)
        let match = document.blocks.first { block in
            guard let range = ranges[block.id] else { return false }
            return selection.location >= range.location && selection.location <= NSMaxRange(range)
        }?.id
        guard match != matchingRenderedBlock else { return }
        matchingRenderedBlock = match
        textView?.needsDisplay = true
        textView?.setAccessibilityHelp(match == nil ? nil : "Corresponding rendered block marked in the margin. Click its marker to jump there.")
        textView?.setAccessibilityCustomActions(match == nil ? [] : [NSAccessibilityCustomAction(name: "Jump to corresponding rendered block") { [weak self] in
            MainActor.assumeIsolated { self?.jumpToRenderedMatch() ?? false }
        }])
    }

    @discardableResult
    func jumpToRenderedMatch() -> Bool {
        guard let id = matchingRenderedBlock, let block = shown.order.first(where: { $0.id == id.uuidString }), let textView else { return false }
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(NSRange(location: block.range.location, length: 0))
        textView.scrollRangeToVisible(block.range)
        return true
    }

    private func updateSourceMarker() {
        guard showSource else { return }
        let caret = selection.location
        let match = shown.order.first { caret >= $0.range.location && caret <= NSMaxRange($0.range) }
            .flatMap { UUID(uuidString: $0.id) }
        let range = match.flatMap { MarkdownSerializer.sourceRanges(document)[$0] }
        if range != matchingSourceRange { matchingSourceRange = range }
    }

    func showFindBar() {
        showFind = true
        findFocusRequests += 1
    }

    func closeFind() {
        showFind = false
        query = ""
        textView?.window?.makeFirstResponder(textView)
    }

    func refreshFind() {
        guard let textView, let storage = textView.textStorage else { return }
        clearFindColors()
        hits.removeAll()
        let needle = query
        guard !needle.isEmpty else {
            findCount = 0
            findPosition = 0
            return
        }
        // Page text and widget matches, merged in reading order: a widget sits at its attachment's position.
        // The text as it reads: a sentence's HTML tags aren't in it, so words either side of one are found together.
        let read = textView.readText(in: NSRange(location: 0, length: storage.length))
        var located: [(position: Int, order: Int, hit: Hit)] = TextSearch.ranges(of: needle, in: read.text, options: findOptions).map {
            let range = read.onPage($0)
            return (range.location, 0, .text(range))
        }
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let widget = ((value as? NSTextAttachment)?.attachmentCell as? ViewCell)?.hosted as? FindableWidget else { return }
            for match in 0..<widget.find(needle, options: findOptions) { located.append((range.location, match, .widget(widget, match, at: range.location))) }
        }
        hits = located.sorted { ($0.position, $0.order) < ($1.position, $1.order) }.map(\.hit)
        findCount = hits.count
        if hits.isEmpty { findPosition = 0; return }
        if findPosition >= hits.count { findPosition = 0 }
        showHit(findPosition)
    }

    func nextHit(_ delta: Int) {
        guard !hits.isEmpty else { return }
        findPosition = (findPosition + delta + hits.count) % hits.count
        showHit(findPosition)
    }

    /// Where a match in the page's text can be replaced: while editing, and only a match that's all on the page
    /// as typed (no hidden tag of a sentence's HTML, no picture or widget inside it). Matches in tables, callouts
    /// and diagrams are theirs to edit.
    private func replaceable(_ hit: Hit) -> NSRange? {
        guard editing, case .text(let range) = hit, let textView, let storage = textView.textStorage, NSMaxRange(range) <= storage.length else { return nil }
        let text = (storage.string as NSString).substring(with: range)
        guard !text.contains("\u{FFFC}"), TextSearch.ranges(of: query, in: text, options: findOptions).first == NSRange(location: 0, length: (text as NSString).length) else { return nil }
        var tagged = false
        storage.enumerateAttribute(HBKey.tag, in: range) { value, _, stop in if value != nil { tagged = true; stop.pointee = true } }
        return tagged ? nil : range
    }

    /// Replaces the match on show and moves to the next. One undo step.
    func replaceCurrent() {
        guard hits.indices.contains(findPosition), let range = replaceable(hits[findPosition]) else { return nextHit(1) }
        replace([range])
    }

    /// Replaces every match in the page's text, as one undo step. Returns how many.
    @discardableResult
    func replaceAll() -> Int {
        let ranges = hits.compactMap(replaceable)
        replace(ranges)
        return ranges.count
    }

    /// Through the text view, last first so the earlier ranges stay put, so the edit is undoable and read back.
    private func replace(_ ranges: [NSRange]) {
        guard let textView, let storage = textView.textStorage, !ranges.isEmpty else { return }
        let undo = textView.undoManager
        undo?.beginUndoGrouping()
        for range in ranges.sorted(by: { $0.location > $1.location }) where textView.shouldChangeText(in: range, replacementString: replacement) {
            storage.replaceCharacters(in: range, with: replacement)
            textView.didChangeText()
        }
        undo?.setActionName("Replace")
        undo?.endUndoGrouping()
        refreshFind()
    }

    /// Goes to a match. The current one is in the theme's find colour, which says where it is: the system's
    /// find indicator is a yellow that no theme has (A8).
    private func showHit(_ index: Int) {
        guard let textView, hits.indices.contains(index) else { return }
        paintHits(index)
        switch hits[index] {
        case .text(let range):
            unfold(containing: range)
            textView.scrollRangeToVisible(range)
        case .widget(let widget, let match, let at):
            // The layout knows where the widget sits even before it's been drawn; its own frame doesn't.
            guard let block = textView.widgetFrame(at: at) else { return }
            let inner = widget.reveal(match)
            let target = NSRect(x: block.minX + inner.minX, y: block.minY + inner.minY, width: inner.width, height: inner.height)
            textView.scrollToVisible(target.insetBy(dx: 0, dy: -60))
        }
    }

    /// Page matches are layout-only attributes, so the text, its code backgrounds, and the selection stay
    /// untouched. Widgets paint their own.
    private func paintHits(_ index: Int) {
        guard let textView, let layout = textView.layoutManager, hits.indices.contains(index) else { return }
        let all = NSRange(location: 0, length: (textView.string as NSString).length)
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        var current: (widget: FindableWidget, match: Int)?
        for (offset, hit) in hits.enumerated() {
            switch hit {
            case .text(let range):
                if offset == index {
                    layout.addTemporaryAttributes([.backgroundColor: theme.findCurrent, .foregroundColor: theme.findInk], forCharacterRange: range)
                } else {
                    layout.addTemporaryAttribute(.backgroundColor, value: theme.findOther, forCharacterRange: range)
                }
            case .widget(let widget, let match, _):
                if offset == index { current = (widget, match) }
            }
        }
        for widget in widgets.liveViews.compactMap({ $0 as? FindableWidget }) {
            widget.highlightMatches(current: current.flatMap { $0.widget === widget ? $0.match : nil })
        }
    }

    /// A jump's place (a heading, a line, a change, a footnote), marked for a moment in the theme's find colour,
    /// where the system's yellow find indicator was.
    func flash(_ range: NSRange) {
        guard let layout = textView?.layoutManager, range.length > 0, NSMaxRange(range) <= layout.textStorage?.length ?? 0 else { return }
        layout.addTemporaryAttributes([.backgroundColor: theme.findCurrent, .foregroundColor: theme.findInk], forCharacterRange: range)
        flashes += 1
        let mine = flashes
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.flashTime) { [weak self] in
            guard let self, self.flashes == mine, let layout = self.textView?.layoutManager,
                  NSMaxRange(range) <= layout.textStorage?.length ?? 0 else { return }
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
            // Find's own marks, where the flash covered them.
            if self.showFind { self.paintHits(self.findPosition) }
        }
    }

    static let flashTime: TimeInterval = 0.9
    private var flashes = 0

    private func clearFindColors() {
        guard let textView, let layout = textView.layoutManager else { return }
        let all = NSRange(location: 0, length: (textView.string as NSString).length)
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        widgets.liveViews.compactMap { $0 as? FindableWidget }.forEach { $0.clearMatches() }
    }

    var exportName: String {
        let stem = (fileName as NSString?)?.deletingPathExtension ?? ""
        return (stem.isEmpty ? "Hashbrown" : stem) + ".pdf"
    }

    var exportMarkdownWithoutCommentsName: String {
        let stem = (fileName as NSString?)?.deletingPathExtension ?? ""
        let ext = (fileName as NSString?)?.pathExtension ?? ""
        let suffix = ext.isEmpty ? "md" : ext
        return (stem.isEmpty ? "Hashbrown" : stem) + " (without comments)." + suffix
    }

    @discardableResult
    func exportMarkdownWithoutComments(to url: URL) -> Bool {
        guard kind == .markdown else { return false }
        let clean = MarkdownComments.strippingComments(from: rawText)
        do {
            try clean.write(to: url, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }

    func exportMarkdownWithoutComments() {
        guard kind == .markdown else { return }
        let panel = NSSavePanel()
        let ext = (fileName as NSString?)?.pathExtension ?? ""
        let type = UTType(filenameExtension: ext.isEmpty ? "md" : ext) ?? .plainText
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = exportMarkdownWithoutCommentsName
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard !exportMarkdownWithoutComments(to: url) else { return }
        let alert = NSAlert()
        alert.messageText = "The Markdown file wasn’t saved"
        alert.informativeText = "Hashbrown couldn’t write “\(url.lastPathComponent)” there. The folder may be read-only or full."
        alert.addButton(withTitle: "Choose Another Place…")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { exportMarkdownWithoutComments() }
    }

    func exportHTML() {
        guard kind == .markdown else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        let title = (exportName as NSString).deletingPathExtension
        panel.nameFieldStringValue = title + ".html"
        panel.message = "The page includes local pictures. Web pictures become links. Comments are left out."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let page = try HTMLExporter.page(markdown: rawText, title: title, beside: fileURL)
            try Data(page.utf8).write(to: url, options: .atomic)
        } catch {
            NSApp.presentError(error)
        }
    }

    func exportPDF() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = exportName
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard !makePDF().write(to: url) else { return }
        let alert = NSAlert()
        alert.messageText = "The PDF wasn’t saved"
        alert.informativeText = "Hashbrown couldn’t write “\(url.lastPathComponent)” there. The folder may be read-only or full."
        alert.addButton(withTitle: "Choose Another Place…")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { exportPDF() }
    }

    func printDocument() {
        let doc = makePDF()
        guard let printView = PDFPrintView(document: doc) else { return }
        let info = NSPrintInfo.shared
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = false
        let op = NSPrintOperation(view: printView, printInfo: info)
        op.run()
    }

    private func makePDF() -> PDFDocument {
        let name: String
        switch kind {
        case .markdown: name = "note.md"
        case .json: name = "note.json"
        case .html: name = "note.html"
        case .yaml: name = "note.yaml"
        case .csv: name = "note.csv"
        case .plain: name = "note.txt"
        case .code(let language): name = "note.\(language)"
        }
        return PDFExporter.document(text: rawText, filename: name, baseURL: baseURL)
    }
}

final class PDFPrintView: NSView {
    let document: PDFDocument
    init?(document: PDFDocument) {
        guard document.pageCount > 0 else { return nil }
        self.document = document
        let page = document.page(at: 0)?.bounds(for: .mediaBox) ?? CGRect(x: 0, y: 0, width: 612, height: 792)
        super.init(frame: NSRect(x: 0, y: 0, width: page.width, height: page.height * CGFloat(document.pageCount)))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let box = page.bounds(for: .mediaBox)
            ctx.saveGState()
            ctx.translateBy(x: 0, y: bounds.height - box.height * CGFloat(index + 1))
            page.draw(with: .mediaBox, to: ctx)
            ctx.restoreGState()
        }
    }
    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: max(document.pageCount, 1))
        return true
    }
    override func rectForPage(_ page: Int) -> NSRect {
        let height = document.page(at: 0)?.bounds(for: .mediaBox).height ?? 792
        return NSRect(x: 0, y: bounds.height - height * CGFloat(page), width: bounds.width, height: height)
    }
}

private extension NSPasteboard.PasteboardType {
    /// A page's own copies, which only a page reads: the blocks as Markdown, and the styled text.
    static let pageMarkdown = Self("\(AppIdentity.bundle).markdown")
    static let pageText = Self("\(AppIdentity.bundle).text")
}

final class HBTextView: NSTextView, NSLayoutManagerDelegate {
    weak var page: PageController?
    var spellScrollWork: DispatchWorkItem?
    var coldRecheckWork: DispatchWorkItem?
    var coldRecheckRange: NSRange?
    var coldRecheckAttempts = 0
    var spellKeyObserver: NotificationToken?
    var spellReadyObserver: NotificationToken?
    var pendingSpellCheckRange: NSRange?
    var spellCheckRequestID = 0
    var spellingCheckCalls = 0
    var lastCheckedVisibleRange = NSRange(location: 0, length: 0)
    var hasSpellingMarks = false

    override func handleTextCheckingResults(_ results: [NSTextCheckingResult], forRange range: NSRange, types checkingTypes: NSTextCheckingTypes, options: [NSSpellChecker.OptionKey: Any] = [:], orthography: NSOrthography, wordCount: Int) {
        if results.contains(where: { $0.resultType == .spelling }) {
            SpellService.shared.markReady()
            cancelRecentlyColdRecheck(ifCoveredBy: range)
        } else if isContinuousSpellCheckingEnabled {
            if !SpellService.shared.isReady {
                observeSpellServiceReady()
                SpellService.shared.nudgeIfNotReady()
            } else if SpellService.shared.isRecentlyCold, range.length > 0 {
                scheduleRecentlyColdRecheck(around: range, delay: 0.5)
            }
        }
        let filtered = filterPageTextCheckingResults(results)
        super.handleTextCheckingResults(filtered, forRange: range, types: checkingTypes, options: options, orthography: orthography, wordCount: wordCount)
        // AppKit checks the raw markup and can erase underlines for words that span tags.
        if hasTags, isContinuousSpellCheckingEnabled, range.length > 0 {
            lastCheckedVisibleRange = NSRange(location: 0, length: 0)
            scheduleVisibleSpellCheck(delay: 0.15)
        }
    }

    override func setSpellingState(_ value: Int, range charRange: NSRange) {
        if value != 0 {
            guard value == NSAttributedString.SpellingState.spelling.rawValue,
                  isContinuousSpellCheckingEnabled,
                  !shouldSkipSpelling(in: charRange),
                  !isValidWordAcrossInlineTags(charRange) else { return }
            hasSpellingMarks = true
        }
        super.setSpellingState(value, range: charRange)
    }

    override func checkSpelling(_ sender: Any?) {
        checkNextMisspelling()
    }

    override func showGuessPanel(_ sender: Any?) {
        guard isEditable, page?.canSpellCheck == true else { return }
        checkNextMisspelling(preferSelection: true)
        NSSpellChecker.shared.spellingPanel.orderFront(sender)
    }

    override func changeSpelling(_ sender: Any?) {
        guard isEditable, page?.canSpellCheck == true else { return }
        super.changeSpelling(sender)
    }

    override func ignoreSpelling(_ sender: Any?) {
        guard isEditable, page?.canSpellCheck == true else { return }
        super.ignoreSpelling(sender)
    }

    override func toggleContinuousSpellChecking(_ sender: Any?) {
        guard page?.canSpellCheck == true else { return }
        AppState.shared.checkSpellingWhileTyping.toggle()
    }

    /// Back from a table cell (Escape, Tab past its end, a click), the style menu shows the page's block again: the
    /// page's own selection may not have moved, so nothing else would tell it.
    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { page?.selectionChanged() }
        return took
    }

    /// Never rich text for other apps: it has the theme's colours, fonts and spacing in it, and a page copied from a
    /// dark theme was white on white in Gmail.
    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        page?.kind == .markdown ? [.html, .string, .pageMarkdown, .pageText] : [.string]
    }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let sel = selectedRange()
        guard let page, page.kind == .markdown, sel.length > 0, let storage = textStorage, NSMaxRange(sel) <= storage.length else {
            return super.writeSelection(to: pboard, types: types)
        }
        let selected = storage.attributedSubstring(from: sel)
        let whole = NSRange(location: 0, length: selected.length)
        let cleaned = NSMutableAttributedString(attributedString: selected)
        selected.enumerateAttribute(HBKey.tag, in: whole, options: .reverse) { value, span, _ in
            if (value as? InlineTagMark)?.neverShow == true { cleaned.deleteCharacters(in: span) }
        }
        pboard.clearContents()
        var wrote = false
        if types.contains(.string) { wrote = pboard.setString(plain(cleaned), forType: .string) }
        if types.contains(.html) {
            let copy = page.selectionForPasting(selected)
            wrote = pboard.setString(copy.html, forType: .html) || wrote
            if let markdown = copy.markdown { pboard.setString(markdown, forType: .pageMarkdown) }
            if let rtf = cleaned.rtf(from: NSRange(location: 0, length: cleaned.length)) { pboard.setData(rtf, forType: .pageText) }
        }
        return wrote
    }

    /// The words alone. A view on the page is one character no other app can show: a table and its like go as their
    /// Markdown, a task's box as a box.
    private func plain(_ selected: NSAttributedString) -> String {
        let text = NSMutableAttributedString(attributedString: selected)
        selected.enumerateAttribute(.attachment, in: NSRange(location: 0, length: selected.length), options: .reverse) { value, span, _ in
            guard value != nil else { return }
            let attrs = selected.attributes(at: span.location, effectiveRange: nil)
            var words = attrs[HBKey.math] as? String ?? ""
            if attrs[HBKey.marker] != nil {
                words = attrs[HBKey.checked] as? Int == 1 ? "☑" : "☐"
            } else if attrs[HBKey.kind] as? String == "widget", attrs[HBKey.part] == nil, let id = attrs[HBKey.block] as? String {
                words = page?.markdown(ofWidget: id) ?? ""
            }
            text.replaceCharacters(in: span, with: words)
        }
        return text.string
    }

    /// Words copied on a page keep their styles on another, in the theme's colours. Paste and Match Style asks for the string.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type != .string, let rtf = pboard.data(forType: .pageText) else { return super.readSelection(from: pboard, type: type) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setData(rtf, forType: .rtf)
        return super.readSelection(from: board, type: .rtf)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = (super.menu(for: event)?.copy() as? NSMenu) ?? NSMenu()
        guard let page, let storage = textStorage, storage.length > 0 else { return menu }
        let point = convert(event.locationInWindow, from: nil)
        let index = min(characterIndexForInsertion(at: point), storage.length - 1)
        let hit = clickedCharacterIndex(for: event) ?? index
        if !isContinuousSpellCheckingEnabled || shouldSkipSpelling(at: hit) || isInValidTagJoinedWord(at: hit) {
            SpellMenu.stripSuggestions(from: menu)
        }
        if page.kind == .json {
            page.selectJSONField(at: index)
            if page.selectedJSONField != nil {
                menu.addItem(ActionMenuItem("Copy JSON Pointer") { [weak page] in page?.copyJSONField(pointer: true) })
                menu.addItem(ActionMenuItem("Copy Value") { [weak page] in page?.copyJSONField(pointer: false) })
            }
            return menu
        }
        guard page.kind == .markdown else { return menu }
        if let sizes = subviews.lazy.compactMap({ $0 as? ImageBlockView }).first(where: {
            $0.frame.contains(point) && $0.containsPicture($0.convert(point, from: self))
        })?.sizeMenu {
            let item = NSMenuItem(title: "Image Size", action: nil, keyEquivalent: "")
            item.submenu = sizes
            menu.insertItem(item, at: 0)
            menu.insertItem(.separator(), at: 1)
        }
        if page.canCommentSelection {
            let comment = ActionMenuItem("Comment…", symbol: "bubble.left") { [weak page] in page?.openCommentComposer() }
            comment.keyEquivalent = "m"
            comment.keyEquivalentModifierMask = [.command, .shift]
            menu.insertItem(comment, at: 0)
            menu.insertItem(.separator(), at: 1)
        }
        if selectedRange().length > 0 {
            menu.addItem(ActionMenuItem("Copy as Markdown") { [weak page] in
                if let page { page.copy(page.selectionMarkdown()) }
            })
        }
        if page.fileURL != nil {
            menu.addItem(ActionMenuItem("Copy Location") { [weak page] in
                if let page { page.copy(page.selectionLocation()) }
            })
        }
        guard let raw = storage.attribute(HBKey.block, at: index, effectiveRange: nil) as? String,
              let id = UUID(uuidString: raw),
              page.document.blocks.contains(where: { block in
                  if case .heading = block { return block.id == id }
                  return false
              }) else { return menu }
        menu.addItem(ActionMenuItem("Copy Section as Markdown") { [weak page] in
            page?.copyMarkdown(block: id, section: true)
        })
        return menu
    }
    /// Longest line for prose; wider windows get wider margins instead of longer lines.
    var measure: CGFloat? { didSet { fitColumn() } }
    private var banner: NSView?
    func setCover(_ image: NSImage?) {
        guard image != nil || banner != nil else { return }
        banner?.removeFromSuperview()
        banner = nil
        textContainerInset.height = image == nil ? 36 : 180
        guard let image else { return }
        let view = NSView(frame: NSRect(x: 0, y: 0, width: bounds.width, height: 144))
        view.autoresizingMask = [.width, .maxYMargin]
        view.wantsLayer = true
        view.layer?.contents = image
        view.layer?.contentsGravity = .resizeAspectFill
        view.layer?.masksToBounds = true
        addSubview(view)
        banner = view
    }

    // Undo and Redo wait while reading for typing edits, so text changes aren't lost; comment actions
    // added/replied/resolved while reading still undo and redo cleanly.
    @objc func undo(_ sender: Any?) {
        guard let page, page.editing || page.canUndoWhileReading else { return }
        undoManager?.undo()
    }

    @objc func redo(_ sender: Any?) {
        guard let page, page.editing || page.canRedoWhileReading else { return }
        undoManager?.redo()
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if let action = item.action {
            if action == #selector(toggleAutomaticSpellingCorrection(_:))
                || action == #selector(toggleGrammarChecking(_:)) {
                (item as? NSMenuItem)?.state = .off
                return false
            }
            if action == #selector(toggleContinuousSpellChecking(_:)) {
                (item as? NSMenuItem)?.state = AppState.shared.checkSpellingWhileTyping ? .on : .off
                return page?.canSpellCheck == true
            }
            if action == #selector(showGuessPanel(_:))
                || action == #selector(checkSpelling(_:))
                || action == #selector(changeSpelling(_:))
                || action == #selector(ignoreSpelling(_:)) {
                return page?.canSpellCheck == true
            }
        }
        guard let manager = undoManager, item.action == #selector(undo(_:)) || item.action == #selector(redo(_:)) else {
            return super.validateUserInterfaceItem(item)
        }
        let undoing = item.action == #selector(undo(_:))
        (item as? NSMenuItem)?.title = undoing ? manager.undoMenuItemTitle : manager.redoMenuItemTitle
        guard let page else { return false }
        if page.editing { return undoing ? manager.canUndo : manager.canRedo }
        return undoing ? page.canUndoWhileReading : page.canRedoWhileReading
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        spellKeyObserver = nil
        if let window {
            spellKeyObserver = NotificationToken(NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isContinuousSpellCheckingEnabled else { return }
                    if !SpellService.shared.isReady {
                        self.observeSpellServiceReady()
                        SpellService.shared.nudgeIfNotReady()
                    } else if self.lastCheckedVisibleRange.length == 0 {
                        self.scheduleVisibleSpellCheck(delay: 0)
                    }
                }
            })
            if isContinuousSpellCheckingEnabled {
                scheduleVisibleSpellCheck(delay: 0)
            }
        } else {
            spellScrollWork?.cancel()
            spellScrollWork = nil
            cancelRecentlyColdRecheck()
            spellReadyObserver = nil
        }
        guard (page == nil && !allowsUndo) || (page?.editing == false && page?.hasCommittedEdits == false) else { return }
        undoManager?.removeAllActions()
        window?.undoManager?.removeAllActions()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        fitColumn()
        // Wide tables take the page's width, which the text layout doesn't track once the column is capped.
        if widthChanged { page?.relayoutAttachments() }
        if isContinuousSpellCheckingEnabled, window != nil,
           lastCheckedVisibleRange.length == 0, newSize.width > 0, newSize.height > 0 {
            scheduleVisibleSpellCheck(delay: 0)
        }
    }

    /// Sizes the column and leaves the inset alone: changing the inset mid-resize makes AppKit jump the scroll position.
    private func fitColumn() {
        guard let container = textContainer else { return }
        // A JSON page's gutter (line numbers, fold triangles) sits in the left margin, widening it when it must.
        let side = max(textContainerInset.width, HBMetrics.pageMargin(width: frame.width))
        let full = max(80, frame.width - side - max(side, numberGutter))
        let width = min(measure ?? full, full)
        guard abs(container.size.width - width) > 0.5 else { return }
        container.size = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        invalidateTextContainerOrigin()
    }

    override var textContainerOrigin: NSPoint {
        let width = textContainer?.size.width ?? 0
        if measure != nil && Typography.current.leftAligned {
            return NSPoint(x: max(numberGutter, textContainerInset.width, HBMetrics.pageMargin(width: bounds.width)), y: textContainerInset.height)
        }
        return NSPoint(x: max(numberGutter, textContainerInset.width, ((bounds.width - width) / 2).rounded()), y: textContainerInset.height)
    }

    /// A JSON page's folded ranges, in order and not overlapping: no glyphs and no height (`JSONFolding.swift`).
    var foldedRanges: [NSRange] = []
    /// Anchored comments currently shown on the page, hovered icon ID, and tracking area (`CommentsUI.swift`).
    var commentSpans: [CommentSpan] = []
    var hoveredCommentID: String?
    private var commentTrackingArea: NSTrackingArea?
    private var pressedCommentIconID: String?
    private var pressedCommentWasOpen = false

    override func accessibilityChildren() -> [Any]? {
        // The same element for the same box, so one VoiceOver is reading stays valid.
        let old = taskElements
        taskElements = taskBoxes().map { box in old.first { $0.matches(box) } ?? box }
        let oldMath = mathElements
        mathElements = inlineMath().map { math in oldMath.first { $0.index == math.index && $0.latex == math.latex } ?? math }
        let oldComments = commentElements
        commentElements = commentIconAccessibilityElements().map { icon in oldComments.first { $0.matches(icon) } ?? icon }
        return (super.accessibilityChildren() ?? []) + (page?.widgets.liveViews ?? []) + taskElements + mathElements + commentElements
    }

    /// Held here: VoiceOver only keeps a reference, and an element nothing holds is gone before it's read.
    private var taskElements: [TaskBoxElement] = []
    private var mathElements: [InlineMathElement] = []
    private var commentElements: [CommentIconElement] = []

    /// Each formula in a sentence, by its attachment character: the text there is only that character, which VoiceOver
    /// read as nothing. A display formula is a widget of its own and reads itself.
    private func inlineMath() -> [InlineMathElement] {
        guard let storage = textStorage else { return [] }
        var found: [InlineMathElement] = []
        storage.enumerateAttribute(HBKey.math, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let latex = value as? String, range.length > 0,
                  (storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment)?.image != nil else { return }
            found.append(InlineMathElement(textView: self, index: range.location, latex: latex))
        }
        return found
    }

    /// The boxes as the text has them now.
    func currentTaskBoxes() -> [TaskBoxElement] { taskBoxes() }

    /// Each task box as a checkbox VoiceOver can read and press.
    private func taskBoxes() -> [TaskBoxElement] {
        guard let storage = textStorage else { return [] }
        let text = storage.string as NSString
        var boxes: [TaskBoxElement] = []
        storage.enumerateAttribute(HBKey.checked, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let checked = value as? Int, checked >= 0 else { return }
            var index = range.location
            while index < NSMaxRange(range) {
                let box = text.range(of: "\u{FFFC}", options: [], range: NSRange(location: index, length: NSMaxRange(range) - index))
                guard box.location != NSNotFound else { break }
                if (storage.attribute(HBKey.marker, at: box.location, effectiveRange: nil) as? Int ?? 0) > 0 {
                    let line = text.lineRange(for: box)
                    let label = text.substring(with: NSRange(location: NSMaxRange(box), length: NSMaxRange(line) - NSMaxRange(box)))
                    boxes.append(TaskBoxElement(textView: self, index: box.location, checked: checked == 1, label: label.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
                index = NSMaxRange(box)
            }
        }
        return boxes
    }

    /// Where a character is on screen, for accessibility.
    func screenRect(forCharacter index: Int) -> NSRect {
        guard let layoutManager, let textContainer, let window else { return .zero }
        let glyphs = layoutManager.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil)
        var rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
        rect.origin.x += textContainerOrigin.x
        rect.origin.y += textContainerOrigin.y
        return window.convertToScreen(convert(rect, to: nil))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = commentTrackingArea { removeTrackingArea(existing) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        commentTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        // The text view still receives movement through the menus and would restore its I-beam.
        let point = convert(event.locationInWindow, from: nil)
        if let list = page?.slashList, !list.isHidden, list.frame.contains(point) {
            NSCursor.arrow.set()
            setHoveredComment(nil)
            return
        }
        super.mouseMoved(with: event)
        updatePointer(at: point, command: event.modifierFlags.contains(.command))
    }

    override func cursorUpdate(with event: NSEvent) {
        updatePointer(at: convert(event.locationInWindow, from: nil), command: event.modifierFlags.contains(.command))
    }

    // Holding Command still over one path shouldn't check the disk on every pixel of movement.
    private var hoverFile: (path: String, base: URL?, root: URL?, exists: Bool)?

    func updatePointer(at point: NSPoint, command: Bool) {
        setHoveredComment(commentSpans.isEmpty ? nil : commentIconHit(at: point))
        let hit = hitTest(convert(point, to: superview))
        let link: Any?
        let normal: NSCursor
        if let field = hit as? LinkField, !field.isEditable {
            link = field.link(at: field.convert(point, from: self), command: command)
            normal = .arrow
        } else if hit === self {
            if hoveredCommentID != nil {
                NSCursor.pointingHand.set()
                return
            }
            normal = isEditable ? .iBeam : .arrow
            if let storage = textStorage, let index = characterHit(at: point) {
                link = storage.attribute(.link, at: index, effectiveRange: nil)
                    ?? (command && page?.kind == .markdown ? Links.FilePath(storage, at: index, in: self) : nil)
            } else {
                link = nil
            }
        } else {
            hoverFile = nil
            return
        }
        if let file = link as? Links.FilePath {
            if hoverFile?.path != file.path || hoverFile?.base != page?.baseURL || hoverFile?.root != page?.repoRoot {
                let exists = file.file(relativeTo: page?.baseURL, repoRoot: page?.repoRoot) != nil
                hoverFile = (file.path, page?.baseURL, page?.repoRoot, exists)
            }
            (hoverFile?.exists == true ? NSCursor.pointingHand : normal).set()
        } else {
            hoverFile = nil
            (link == nil ? normal : NSCursor.pointingHand).set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hoverFile = nil
        setHoveredComment(nil)
    }

    override func resetCursorRects() {
        if isEditable { super.resetCursorRects() }
        for layout in commentIconLayouts() {
            addCursorRect(layout.rect, cursor: .pointingHand)
        }
    }

    override func magnify(with event: NSEvent) {
        let anchor = convert(event.locationInWindow, from: nil)
        page?.zoom(by: 1 + event.magnification, anchor: anchor)
    }

    var shouldOpenCommentOnWashClick: Bool {
        page?.editing != true
    }

    /// `NSTextView.hitTest(_:)` rejects points beyond the text container's right edge, which is where
    /// margin comment icons sit. Claim hits on those icons so clicks reach `mouseDown`/`mouseUp`.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let hit = super.hitTest(point) { return hit }
        guard !isHiddenOrHasHiddenAncestor, !commentSpans.isEmpty else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local), commentIconHit(at: local) != nil else { return nil }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        pressedCommentIconID = nil
        pressedCommentWasOpen = false
        let clickPoint = convert(event.locationInWindow, from: nil)
        if let page, page.showSource, let id = page.matchingRenderedBlock,
           let block = page.shown.order.first(where: { $0.id == id.uuidString }),
           sourceMarkerRect(for: block.range).insetBy(dx: -4, dy: -2).contains(clickPoint) {
            page.jumpToRenderedMatch()
            return
        }
        if let line = foldLine(at: clickPoint) {
            page?.toggleFold(line: line)
            return
        }
        if let commentID = commentIconHit(at: clickPoint) {
            pressedCommentIconID = commentID
            // Double-clicking an icon opens (or keeps open) its thread rather than toggling it shut.
            pressedCommentWasOpen = event.clickCount == 1
                && (page?.activeCommentID == commentID
                    || page?.wasTransientlyClosed(commentID, by: event.eventNumber) == true)
            return
        }
        if toggleTask(atIndex: characterIndexForInsertion(at: clickPoint)) { return }
        if event.modifierFlags.contains(.command), let page, page.kind == .markdown,
           let storage = textStorage, let index = characterHit(at: clickPoint),
           let path = Links.FilePath(storage, at: index, in: self), page.open(path) { return }
        let washedID = (shouldOpenCommentOnWashClick && event.clickCount == 1 && !commentSpans.isEmpty)
            ? commentSpanHit(at: clickPoint)
            : nil
        let wasOpenCommentID = page?.activeCommentID
            ?? (washedID.flatMap { page?.wasTransientlyClosed($0, by: event.eventNumber) == true ? $0 : nil })
        let clickedLink = washedID != nil && characterHit(at: clickPoint).map {
            textStorage?.attribute(.link, at: $0, effectiveRange: nil) != nil
        } == true
        super.mouseDown(with: event)
        // TextKit picks the side of a wide attachment by x, even when the click was in the gap below it.
        if page?.editing == true, event.clickCount == 1, selectedRange().length == 0 {
            let at = selectedRange().location
            if let frame = widgetFrame(at: at), clickPoint.y >= frame.maxY {
                setSelectedRange(NSRange(location: at + 1, length: 0))
            } else if at > 0, let frame = widgetFrame(at: at - 1), clickPoint.y < frame.minY {
                setSelectedRange(NSRange(location: at - 1, length: 0))
            }
        }
        if let washedID, !clickedLink, selectedRange().length == 0 {
            if wasOpenCommentID == washedID {
                page?.closeCommentPopover()
            } else {
                openComment(id: washedID)
            }
        }
    }

    override func mouseUp(with event: NSEvent) {
        if let pressed = pressedCommentIconID {
            let wasOpen = pressedCommentWasOpen
            pressedCommentIconID = nil
            pressedCommentWasOpen = false
            let upPoint = convert(event.locationInWindow, from: nil)
            if commentIconHit(at: upPoint) == pressed {
                if wasOpen {
                    page?.closeCommentPopover()
                } else if page?.activeCommentID != pressed {
                    openComment(id: pressed)
                }
            }
            return
        }
        super.mouseUp(with: event)
    }

    private func characterHit(at point: NSPoint) -> Int? {
        guard let storage = textStorage, storage.length > 0, let layoutManager, let textContainer else { return nil }
        let containerPoint = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyphIdx = layoutManager.glyphIndex(for: containerPoint, in: textContainer)
        guard glyphIdx < layoutManager.numberOfGlyphs,
              layoutManager.boundingRect(forGlyphRange: NSRange(location: glyphIdx, length: 1), in: textContainer).contains(containerPoint) else { return nil }
        let charIdx = layoutManager.characterIndexForGlyph(at: glyphIdx)
        return charIdx < storage.length ? charIdx : nil
    }

    // MARK: Typing, pasting and dropping

    /// Full range of a hidden comment marker (`neverShow`) starting at or containing `index`.
    private func hiddenCommentMarkerStarting(at index: Int) -> NSRange? {
        guard hasTags, let storage = textStorage, index >= 0, index < storage.length else { return nil }
        guard let mark = storage.attribute(HBKey.tag, at: index, effectiveRange: nil) as? InlineTagMark,
              mark.neverShow else { return nil }
        var start = index
        while start > 0, (storage.attribute(HBKey.tag, at: start - 1, effectiveRange: nil) as? InlineTagMark) === mark { start -= 1 }
        var end = index + 1
        while end < storage.length, (storage.attribute(HBKey.tag, at: end, effectiveRange: nil) as? InlineTagMark) === mark { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    /// Full range of a hidden comment marker (`neverShow`) ending immediately before `index`.
    private func hiddenCommentMarkerEnding(at index: Int) -> NSRange? {
        guard hasTags, let storage = textStorage, index > 0, index <= storage.length else { return nil }
        guard let mark = storage.attribute(HBKey.tag, at: index - 1, effectiveRange: nil) as? InlineTagMark,
              mark.neverShow else { return nil }
        var start = index - 1
        while start > 0, (storage.attribute(HBKey.tag, at: start - 1, effectiveRange: nil) as? InlineTagMark) === mark { start -= 1 }
        var end = index
        while end < storage.length, (storage.attribute(HBKey.tag, at: end, effectiveRange: nil) as? InlineTagMark) === mark { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    /// Full range of a hidden comment marker (`neverShow`) if `index` falls strictly inside it.
    private func hiddenCommentMarkerRange(containing index: Int) -> NSRange? {
        guard let marker = hiddenCommentMarkerStarting(at: index), index > marker.location else { return nil }
        return marker
    }

    /// Skips forward past any hidden comment markers so a collapsed caret never sits on a `.null` glyph.
    func skipHiddenCommentMarkersForward(from index: Int) -> Int {
        guard hasTags, let storage = textStorage else { return index }
        var pos = min(max(index, 0), storage.length)
        while pos < storage.length, let marker = hiddenCommentMarkerStarting(at: pos) {
            pos = NSMaxRange(marker)
        }
        return pos
    }

    /// Skips backward past any contiguous hidden comment markers immediately preceding `index`.
    private func skipHiddenCommentMarkersBackward(from index: Int) -> Int {
        guard hasTags, let storage = textStorage else { return index }
        var pos = min(max(index, 0), storage.length)
        while pos > 0, let marker = hiddenCommentMarkerEnding(at: pos) {
            pos = marker.location
        }
        return pos
    }

    private func stepVisibleRight(from index: Int) -> Int {
        guard let storage = textStorage else { return index }
        let ns = storage.string as NSString
        var pos = skipHiddenCommentMarkersForward(from: index)
        if pos < storage.length {
            pos = NSMaxRange(ns.rangeOfComposedCharacterSequence(at: pos))
        }
        return skipHiddenCommentMarkersForward(from: pos)
    }

    private func stepVisibleLeft(from index: Int) -> Int {
        guard let storage = textStorage else { return index }
        let ns = storage.string as NSString
        let pos = skipHiddenCommentMarkersBackward(from: index)
        if pos > 0 {
            return ns.rangeOfComposedCharacterSequence(at: pos - 1).location
        }
        return skipHiddenCommentMarkersForward(from: 0)
    }

    override func moveRight(_ sender: Any?) {
        guard hasTags, let storage = textStorage, storage.length > 0 else { return super.moveRight(sender) }
        let sel = selectedRange()
        if sel.length > 0 {
            let end = NSMaxRange(sel)
            if hiddenCommentMarkerStarting(at: end) != nil {
                let target = NSRange(location: skipHiddenCommentMarkersForward(from: end), length: 0)
                setSelectedRange(target)
                scrollRangeToVisible(target)
                return
            }
            return super.moveRight(sender)
        }
        let pos = sel.location
        let ns = storage.string as NSString
        let next = pos < storage.length ? NSMaxRange(ns.rangeOfComposedCharacterSequence(at: pos)) : pos
        if hiddenCommentMarkerStarting(at: pos) != nil || hiddenCommentMarkerStarting(at: next) != nil {
            let target = NSRange(location: stepVisibleRight(from: pos), length: 0)
            setSelectedRange(target)
            scrollRangeToVisible(target)
            return
        }
        super.moveRight(sender)
    }

    override func moveForward(_ sender: Any?) {
        moveRight(sender)
    }

    override func moveLeft(_ sender: Any?) {
        guard hasTags, let storage = textStorage, storage.length > 0 else { return super.moveLeft(sender) }
        let sel = selectedRange()
        if sel.length > 0 {
            if hiddenCommentMarkerStarting(at: sel.location) != nil {
                let target = NSRange(location: skipHiddenCommentMarkersForward(from: sel.location), length: 0)
                setSelectedRange(target)
                scrollRangeToVisible(target)
                return
            }
            return super.moveLeft(sender)
        }
        let pos = sel.location
        if hiddenCommentMarkerStarting(at: pos) != nil || hiddenCommentMarkerEnding(at: pos) != nil {
            let target = NSRange(location: stepVisibleLeft(from: pos), length: 0)
            setSelectedRange(target)
            scrollRangeToVisible(target)
            return
        }
        super.moveLeft(sender)
    }

    override func moveBackward(_ sender: Any?) {
        moveLeft(sender)
    }

    override func moveRightAndModifySelection(_ sender: Any?) {
        guard hasTags, let storage = textStorage, storage.length > 0 else { return super.moveRightAndModifySelection(sender) }
        let sel = selectedRange()
        let end = NSMaxRange(sel)
        let ns = storage.string as NSString
        let next = end < storage.length ? NSMaxRange(ns.rangeOfComposedCharacterSequence(at: end)) : end
        if hiddenCommentMarkerStarting(at: end) != nil || hiddenCommentMarkerStarting(at: next) != nil {
            let newEnd = stepVisibleRight(from: end)
            let target = NSRange(location: sel.location, length: max(0, newEnd - sel.location))
            setSelectedRange(target)
            scrollRangeToVisible(NSRange(location: newEnd, length: 0))
            return
        }
        super.moveRightAndModifySelection(sender)
    }

    override func moveLeftAndModifySelection(_ sender: Any?) {
        guard hasTags, let storage = textStorage, storage.length > 0 else { return super.moveLeftAndModifySelection(sender) }
        let sel = selectedRange()
        if hiddenCommentMarkerStarting(at: sel.location) != nil || hiddenCommentMarkerEnding(at: sel.location) != nil {
            let newStart = stepVisibleLeft(from: sel.location)
            let target = NSRange(location: newStart, length: max(0, NSMaxRange(sel) - newStart))
            setSelectedRange(target)
            scrollRangeToVisible(NSRange(location: newStart, length: 0))
            return
        }
        super.moveLeftAndModifySelection(sender)
    }

    /// Whether `range` contains a hidden comment marker for `id` with the given `closing` polarity.
    private func containsHiddenCommentMarker(id: String, closing: Bool, in range: NSRange) -> Bool {
        guard hasTags, let storage = textStorage, range.length > 0 else { return false }
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
        guard clamped.length > 0 else { return false }
        var found = false
        storage.enumerateAttribute(HBKey.tag, in: clamped, options: []) { value, _, stop in
            if let mark = value as? InlineTagMark,
               let marker = mark.commentMarker,
               marker.id == id, marker.closing == closing {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    /// Trims any hidden comment marker split across or unpaired at the edges of `range`, while keeping a
    /// matched opening+closing pair intact when both markers lie inside `range` (so replacing the whole
    /// commented phrase removes both markers cleanly instead of leaving an orphan).
    private func trimHiddenCommentMarkers(in range: NSRange) -> NSRange {
        guard hasTags, let storage = textStorage, storage.length > 0 else { return range }
        if range.length == 0 {
            return NSRange(location: skipHiddenCommentMarkersForward(from: range.location), length: 0)
        }
        var start = range.location
        var end = NSMaxRange(range)
        if let marker = hiddenCommentMarkerRange(containing: start) { start = NSMaxRange(marker) }
        if let marker = hiddenCommentMarkerRange(containing: end) { end = marker.location }
        while start < end, let marker = hiddenCommentMarkerStarting(at: start),
              let mark = storage.attribute(HBKey.tag, at: start, effectiveRange: nil) as? InlineTagMark,
              let info = mark.commentMarker {
            if !info.closing {
                let rest = NSRange(location: NSMaxRange(marker), length: max(0, end - NSMaxRange(marker)))
                if containsHiddenCommentMarker(id: info.id, closing: true, in: rest) { break }
            }
            start = min(NSMaxRange(marker), end)
        }
        while end > start, let marker = hiddenCommentMarkerEnding(at: end),
              let mark = storage.attribute(HBKey.tag, at: end - 1, effectiveRange: nil) as? InlineTagMark,
              let info = mark.commentMarker {
            if info.closing {
                let before = NSRange(location: start, length: max(0, marker.location - start))
                if containsHiddenCommentMarker(id: info.id, closing: false, in: before) { break }
            }
            end = max(marker.location, start)
        }
        if start < end { return NSRange(location: start, length: end - start) }
        return NSRange(location: skipHiddenCommentMarkersForward(from: start), length: 0)
    }

    private func keepSelectionOffHiddenCommentMarkers() {
        guard hasTags, let storage = textStorage, storage.length > 0 else { return }
        let sel = selectedRange()
        let adjusted = trimHiddenCommentMarkers(in: sel)
        if adjusted != sel { setSelectedRange(adjusted) }
    }

    override func moveToLeftEndOfLine(_ sender: Any?) {
        super.moveToLeftEndOfLine(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveToLeftEndOfLineAndModifySelection(_ sender: Any?) {
        super.moveToLeftEndOfLineAndModifySelection(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveToBeginningOfLine(_ sender: Any?) {
        super.moveToBeginningOfLine(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveToBeginningOfLineAndModifySelection(_ sender: Any?) {
        super.moveToBeginningOfLineAndModifySelection(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveToRightEndOfLine(_ sender: Any?) {
        super.moveToRightEndOfLine(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) {
        super.moveToRightEndOfLineAndModifySelection(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveToEndOfLine(_ sender: Any?) {
        super.moveToEndOfLine(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveToEndOfLineAndModifySelection(_ sender: Any?) {
        super.moveToEndOfLineAndModifySelection(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveToBeginningOfParagraph(_ sender: Any?) {
        super.moveToBeginningOfParagraph(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveToBeginningOfParagraphAndModifySelection(_ sender: Any?) {
        super.moveToBeginningOfParagraphAndModifySelection(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveToEndOfParagraph(_ sender: Any?) {
        super.moveToEndOfParagraph(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveToEndOfParagraphAndModifySelection(_ sender: Any?) {
        super.moveToEndOfParagraphAndModifySelection(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveParagraphBackwardAndModifySelection(_ sender: Any?) {
        super.moveParagraphBackwardAndModifySelection(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveParagraphForwardAndModifySelection(_ sender: Any?) {
        super.moveParagraphForwardAndModifySelection(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveToBeginningOfDocument(_ sender: Any?) {
        super.moveToBeginningOfDocument(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) {
        super.moveToBeginningOfDocumentAndModifySelection(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveToEndOfDocument(_ sender: Any?) {
        super.moveToEndOfDocument(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) {
        super.moveToEndOfDocumentAndModifySelection(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveUp(_ sender: Any?) {
        super.moveUp(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveUpAndModifySelection(_ sender: Any?) {
        super.moveUpAndModifySelection(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveDown(_ sender: Any?) {
        super.moveDown(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveDownAndModifySelection(_ sender: Any?) {
        super.moveDownAndModifySelection(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveWordLeft(_ sender: Any?) {
        if hasTags, let storage = textStorage, storage.length > 0, selectedRange().length == 0 {
            let start = selectedRange().location
            if hiddenCommentMarkerEnding(at: start) != nil {
                setSelectedRange(NSRange(location: skipHiddenCommentMarkersBackward(from: start), length: 0))
            }
            super.moveWordLeft(sender)
            var guardCount = 0
            while guardCount < 8, selectedRange().length == 0,
                  let marker = hiddenCommentMarkerStarting(at: selectedRange().location),
                  marker.location > 0 {
                let target = skipHiddenCommentMarkersBackward(from: marker.location)
                setSelectedRange(NSRange(location: target, length: 0))
                super.moveWordLeft(sender)
                if selectedRange().location == target { break }
                guardCount += 1
            }
            keepSelectionOffHiddenCommentMarkers()
            return
        }
        super.moveWordLeft(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveWordBackward(_ sender: Any?) {
        moveWordLeft(sender)
    }

    override func moveWordLeftAndModifySelection(_ sender: Any?) {
        super.moveWordLeftAndModifySelection(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveWordBackwardAndModifySelection(_ sender: Any?) {
        super.moveWordBackwardAndModifySelection(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveWordRight(_ sender: Any?) {
        if hasTags, let storage = textStorage, storage.length > 0, selectedRange().length == 0 {
            let start = selectedRange().location
            if hiddenCommentMarkerStarting(at: start) != nil {
                setSelectedRange(NSRange(location: skipHiddenCommentMarkersForward(from: start), length: 0))
            }
            super.moveWordRight(sender)
            var guardCount = 0
            while guardCount < 8, selectedRange().length == 0,
                  let marker = hiddenCommentMarkerStarting(at: selectedRange().location),
                  NSMaxRange(marker) < storage.length {
                let target = skipHiddenCommentMarkersForward(from: NSMaxRange(marker))
                setSelectedRange(NSRange(location: target, length: 0))
                super.moveWordRight(sender)
                if selectedRange().location == target { break }
                guardCount += 1
            }
            keepSelectionOffHiddenCommentMarkers()
            return
        }
        super.moveWordRight(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveWordForward(_ sender: Any?) {
        moveWordRight(sender)
    }

    override func moveWordRightAndModifySelection(_ sender: Any?) {
        super.moveWordRightAndModifySelection(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func moveWordForwardAndModifySelection(_ sender: Any?) {
        super.moveWordForwardAndModifySelection(sender)
        keepSelectionOffHiddenCommentMarkers()
    }

    override func selectionRange(forProposedRange proposedCharRange: NSRange, granularity: NSSelectionGranularity) -> NSRange {
        let range = super.selectionRange(forProposedRange: proposedCharRange, granularity: granularity)
        return trimHiddenCommentMarkers(in: range)
    }

    /// Backspace beside a hidden comment marker skips over the marker to delete the visible character before it,
    /// so hidden comment markers can never be broken open into visible text.
    override func deleteBackward(_ sender: Any?) {
        if page?.editing == true, hasTags, let storage = textStorage, selectedRange().length == 0 {
            var pos = selectedRange().location
            var skipped = false
            while pos > 0,
                  let mark = storage.attribute(HBKey.tag, at: pos - 1, effectiveRange: nil) as? InlineTagMark,
                  mark.neverShow {
                var run = NSRange()
                _ = storage.attribute(HBKey.tag, at: pos - 1, effectiveRange: &run)
                pos = run.location
                skipped = true
            }
            if skipped {
                guard pos > 0 else { return }
                setSelectedRange(NSRange(location: pos, length: 0))
            }
        }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        if page?.editing == true, hasTags, let storage = textStorage, selectedRange().length == 0 {
            var pos = selectedRange().location
            var skipped = false
            while pos < storage.length,
                  let mark = storage.attribute(HBKey.tag, at: pos, effectiveRange: nil) as? InlineTagMark,
                  mark.neverShow {
                var run = NSRange()
                _ = storage.attribute(HBKey.tag, at: pos, effectiveRange: &run)
                pos = NSMaxRange(run)
                skipped = true
            }
            if skipped {
                guard pos < storage.length else { return }
                setSelectedRange(NSRange(location: pos, length: 0))
            }
        }
        super.deleteForward(sender)
    }

    /// A space after a Markdown marker makes the block it stands for, and `/` on an empty line offers every block.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        if let text = string as? String, let page {
            let range = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
            if text == "*", range.length == 0, range == selectedRange(), !hasMarkedText(), page.completeBold(before: range.location) { return }
            if text == "]", range.length == 0, range == selectedRange(), page.completeWikiLink(before: range.location) { return }
            if range.length == 0, text == " ", page.typedMarker(before: range.location) { return }
            if text == "/", range.length == 0, range == selectedRange(), page.editing, page.kind == .markdown,
               page.prepareSlashLine(at: range.location) {
                // The slash is typed, and a list of blocks opens under it that the next letters narrow (Slash.swift).
                let start = selectedRange()
                super.insertText(string, replacementRange: start)
                page.beginSlash(at: start.location)
                return
            }
            if text == "@", range == selectedRange(), page.editing, page.kind == .markdown, page.atWordStart(range.location) {
                // A list of this file's headings and the window's files, for a link (Slash.swift). Not inside a word,
                // so an email address types as it is.
                super.insertText(string, replacementRange: replacementRange)
                page.beginSlash(at: range.location, trigger: "@")
                return
            }
        }
        super.insertText(string, replacementRange: replacementRange)
    }

    /// Files and pictures on the clipboard go in as links and pictures, Markdown with structure as blocks, and a
    /// web address over a selection links it. Everything else pastes as it always did.
    override func paste(_ sender: Any?) {
        if !takes(.general) { super.paste(sender) }
    }

    /// Whether the page took what's on `board` itself.
    func takes(_ board: NSPasteboard) -> Bool {
        guard let page, page.editing, page.kind == .markdown else { return false }
        let files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !files.isEmpty, page.drop(files, titles: [], at: selectedRange().location) { return true }
        let text = board.string(forType: .pageMarkdown) ?? board.string(forType: .string)
        if text == nil, let image = NSImage(pasteboard: board), let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            _ = page.insertImage(png: png)
            return true
        }
        return text.map(page.paste) ?? false
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { super.acceptableDragTypes + [.fileURL, .URL] }

    /// The files or web addresses being dragged in from elsewhere, while the page can take them.
    private func dropped(_ info: NSDraggingInfo) -> [URL] {
        guard let page, page.editing, page.kind == .markdown, (info.draggingSource as AnyObject?) !== self else { return [] }
        return (info.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]) ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = super.draggingEntered(sender)
        return dropped(sender).isEmpty ? operation : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = super.draggingUpdated(sender)
        return dropped(sender).isEmpty ? operation : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = dropped(sender)
        guard let page, !urls.isEmpty else { return super.performDragOperation(sender) }
        let index = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
        // Browsers send the page's title along with its address.
        let title = sender.draggingPasteboard.string(forType: NSPasteboard.PasteboardType("public.url-name"))
        return page.drop(urls, titles: [title], at: index)
    }

    // MARK: Quote bars and change bars

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        drawNumberGutter(in: rect)
        guard let page, page.kind == .markdown, let layoutManager, let textContainer, let storage = textStorage, storage.length > 0 else { return }
        let origin = textContainerOrigin
        let glyphs = layoutManager.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: textContainer)
        let visible = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        drawComments(in: rect, visible: visible)
        // Solid, since a quote's paragraphs overlap by a hair and see-through bars would show the seams.
        (page.theme.quoteBar.blended(withFraction: 0.35, of: page.theme.paper) ?? page.theme.quoteBar).setFill()
        for bar in quoteBars(in: visible) { NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill() }
        if page.showSource, let id = page.matchingRenderedBlock,
           let block = page.shown.order.first(where: { $0.id == id.uuidString }),
           NSIntersectionRange(block.range, visible).length > 0 {
            page.theme.accent.setFill()
            NSBezierPath(roundedRect: sourceMarkerRect(for: block.range), xRadius: 1.5, yRadius: 1.5).fill()
        }
        // In the margin: green beside a block the last commit doesn't have, amber beside one that's changed,
        // and a red notch where something was removed.
        guard page.showChanges || page.showHistory, !(page.changes.isEmpty && page.removedBefore.isEmpty && !page.removedAtEnd) else { return }
        for entry in page.shown.order where NSIntersectionRange(entry.range, visible).length > 0 {
            let bar = changeBar(for: entry.range)
            if let change = page.changes[entry.id] {
                page.theme.calloutColor(change == .added ? .tip : .warning).setFill()
                NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
            }
            if page.removedBefore.contains(entry.id) { notch(at: NSPoint(x: bar.minX, y: bar.minY - 3), color: page.theme.calloutColor(.caution)) }
        }
        if page.removedAtEnd, let last = page.shown.order.last, NSIntersectionRange(last.range, visible).length > 0 {
            let bar = changeBar(for: last.range)
            notch(at: NSPoint(x: bar.minX, y: bar.maxY + 3), color: page.theme.calloutColor(.caution))
        }
    }

    /// Glyph range for `charRange` with any leading left-out inline HTML tags skipped so CoreText does not
    /// snap the range backward across `.null` glyphs onto the preceding line (e.g. a quote or change bar).
    func visibleGlyphRange(for charRange: NSRange) -> NSRange {
        guard let layoutManager, let storage = textStorage, charRange.length > 0 else {
            return NSRange(location: 0, length: 0)
        }
        var start = charRange.location
        let end = min(NSMaxRange(charRange), storage.length)
        if hasTags {
            while start < end, let mark = storage.attribute(HBKey.tag, at: start, effectiveRange: nil) as? InlineTagMark {
                var run = NSRange()
                _ = storage.attribute(HBKey.tag, at: start, effectiveRange: &run)
                if leftOut(mark, run) {
                    start = NSMaxRange(run)
                } else {
                    break
                }
            }
        }
        guard start < end else { return NSRange(location: 0, length: 0) }
        return layoutManager.glyphRange(forCharacterRange: NSRange(location: start, length: end - start), actualCharacterRange: nil)
    }

    /// Where a block's change bar goes: in the margin beside it, as tall as the block. A table wider than the
    /// column starts left of the column, so its bar moves out with it and doesn't run down through its cells.
    func changeBar(for range: NSRange) -> NSRect {
        guard let layoutManager, let textContainer else { return .zero }
        let origin = textContainerOrigin
        let box = layoutManager.boundingRect(forGlyphRange: visibleGlyphRange(for: range), in: textContainer)
            .offsetBy(dx: origin.x, dy: origin.y)
        let left = leftEdge(of: range)
        // Sixteen points clear of the block. A table at the page's edge leaves less room than that.
        // shortcut: beside such a table in a quote two deep the bar meets the outer quote's bar; widen the
        // table's margin (ViewCell.hostedFrame) if that's ever seen.
        let x = left - 16 >= 6 ? left - 16 : max(1, min(6, left - 7))
        return NSRect(x: x, y: box.minY, width: 4, height: box.height)
    }

    private func sourceMarkerRect(for range: NSRange) -> NSRect {
        let bar = changeBar(for: range)
        return NSRect(x: max(1, min(bar.maxX + 3, leftEdge(of: range) - 4)), y: bar.minY, width: 3, height: bar.height)
    }

    /// A quote's bars in a range of the page: one down the side of each of its pieces, and one more for each
    /// quote inside it. Beside a table that breaks out of the column they move out with it.
    func quoteBars(in range: NSRange) -> [NSRect] {
        guard let layoutManager, let textContainer, let storage = textStorage else { return [] }
        let origin = textContainerOrigin
        var bars: [NSRect] = []
        storage.enumerateAttribute(HBKey.part, in: range) { value, piece, _ in
            guard let path = value as? [Int] else { return }
            let box = layoutManager.boundingRect(forGlyphRange: visibleGlyphRange(for: piece), in: textContainer)
            let left = leftEdge(of: piece)
            for level in 0..<path.count {
                bars.append(NSRect(x: left + CGFloat(level) * 6, y: origin.y + box.minY, width: 3, height: box.height))
            }
        }
        return bars
    }

    /// The left edge of what stands in a range of the page: the column's, or further left where a table in it
    /// breaks out of the column, with room for the bars of the quotes that table is in. Every widget in the
    /// range counts: a quote is one block, and its table is rarely its first piece.
    private func leftEdge(of range: NSRange) -> CGFloat {
        let column = textContainerOrigin.x + ((textContainer as? PageColumn)?.sectionInset(at: range.location) ?? 0)
        guard let storage = textStorage else { return column }
        var left = column
        eachWidget(in: range) { index, _ in
            guard let frame = widgetFrame(at: index), frame.minX < column else { return }
            let quotes = (storage.attribute(HBKey.part, at: index, effectiveRange: nil) as? [Int])?.count ?? 0
            left = min(left, frame.minX - CGFloat(quotes) * 6)
        }
        return left
    }

    // MARK: Widgets

    /// Every widget in a range of the page's text: where its attachment is, and its cell. It looks for the
    /// attachments' own character, since walking the text's attributes is far slower on a long page.
    private func eachWidget(in range: NSRange, _ body: (Int, ViewCell) -> Void) {
        guard let storage = textStorage else { return }
        let text = storage.mutableString
        var rest = NSIntersectionRange(range, NSRange(location: 0, length: text.length))
        while rest.length > 0 {
            let found = text.range(of: "\u{FFFC}", options: .literal, range: rest)
            guard found.location != NSNotFound else { break }
            rest = NSRange(location: found.location + 1, length: NSMaxRange(rest) - found.location - 1)
            if let cell = (storage.attribute(.attachment, at: found.location, effectiveRange: nil) as? NSTextAttachment)?.attachmentCell as? ViewCell {
                body(found.location, cell)
            }
        }
    }

    /// The frame of the widget whose attachment is at `index`, from where the layout has it: the frame drawing
    /// gives it, known before it's drawn.
    func widgetFrame(at index: Int) -> NSRect? {
        guard let layoutManager, let storage = textStorage, index < storage.length,
              let attachment = storage.attribute(.attachment, at: index, effectiveRange: nil) as? FlexAttachment,
              let cell = attachment.attachmentCell as? ViewCell else { return nil }
        let glyph = layoutManager.glyphIndexForCharacter(at: index)
        // Laying the line out, if it isn't, is what gives the attachment its size.
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let place = layoutManager.location(forGlyphAt: glyph)
        let size = attachment.placeSize
        let origin = textContainerOrigin
        let cellFrame = NSRect(x: origin.x + line.minX + place.x, y: origin.y + line.minY + place.y - size.height, width: size.width, height: size.height)
        return cell.hostedFrame(for: cellFrame, in: self, width: attachment.drawnWidth)
    }

    /// Drawing places only the widgets in the part of the page being drawn. One the layout has since moved out
    /// of that part (a wider window makes the tables above it shorter) would stay where it was, over other
    /// blocks. So once a new layout is whole, every widget on the page goes where that layout has it, and one
    /// whose block was deleted goes: nothing else takes it out, and Undo draws it again (`ViewCell`).
    func placeWidgets() {
        guard let storage = textStorage, subviews.contains(where: { $0 is PageWidget }) else { return }
        // A layout completes after every keystroke, so this must cost next to nothing: widgetFrame reuses the
        // sizes the layout worked out (measuring the tables again took 18 ms a call on a 340 KB page; this
        // takes 0.2 ms).
        var inText: Set<ObjectIdentifier> = []
        eachWidget(in: NSRange(location: 0, length: storage.length)) { index, cell in
            inText.insert(ObjectIdentifier(cell.hosted))
            guard cell.hosted.superview === self, let frame = widgetFrame(at: index), frame != cell.hosted.frame else { return }
            cell.hosted.frame = frame
        }
        for view in subviews where view is PageWidget && !inText.contains(ObjectIdentifier(view)) {
            // The caret was in it (a table just inserted, then undone): the page gets the keyboard.
            if let focus = window?.firstResponder as? NSView, focus.isDescendant(of: view) { window?.makeFirstResponder(self) }
            view.removeFromSuperview()
        }
    }

    func layoutManager(_ layoutManager: NSLayoutManager, didCompleteLayoutFor textContainer: NSTextContainer?, atEnd layoutFinishedFlag: Bool) {
        if layoutFinishedFlag { placeWidgets() }
    }

    // MARK: HTML tags in a sentence

    /// Whether the page has any (set when it's drawn), so pages without them pay nothing below.
    private(set) var hasTags = false
    /// The blocks whose tags were last looked at, to put them away again when the caret leaves.
    private var tagScan = NSRange(location: 0, length: 0)

    /// The page was drawn again: its tags are new ones, all left out.
    func tagsChanged() {
        tagScan = NSRange(location: 0, length: 0)
        hasTags = false
        guard let storage = textStorage else { return }
        storage.enumerateAttribute(HBKey.tag, in: NSRange(location: 0, length: storage.length)) { value, _, stop in
            if value != nil { hasTags = true; stop.pointee = true }
        }
        refreshCommentSpans()
    }

    /// Text has just changed in `range` (nil: anywhere). If that brought the page its first tags (pasted
    /// Markdown, an Undo), they're left out of the layout from here on like any others.
    func lookForTags(in range: NSRange?) {
        guard !hasTags, let storage = textStorage else { return }
        let whole = NSRange(location: 0, length: storage.length)
        let changed = range.map { NSIntersectionRange($0, whole) } ?? whole
        storage.enumerateAttribute(HBKey.tag, in: changed) { value, _, stop in
            if value != nil { hasTags = true; stop.pointee = true }
        }
        if hasTags { layoutManager?.invalidateGlyphs(forCharacterRange: changed, changeInLength: 0, actualCharacterRange: nil) }
    }

    /// Each tag in a range of the page: its mark and where its characters are.
    private func tags(in range: NSRange) -> [(mark: InlineTagMark, range: NSRange)] {
        var found: [(mark: InlineTagMark, range: NSRange)] = []
        textStorage?.enumerateAttribute(HBKey.tag, in: range) { value, span, _ in
            guard let mark = value as? InlineTagMark else { return }
            // One tag restyled in part is still one tag.
            if let last = found.last, last.mark === mark, NSMaxRange(last.range) == span.location {
                found[found.count - 1].range.length += span.length
            } else {
                found.append((mark, span))
            }
        }
        return found
    }

    /// Whether the layout leaves a tag's characters out: it's still a whole tag, and isn't being shown.
    private func leftOut(_ mark: InlineTagMark, _ range: NSRange) -> Bool {
        guard !mark.shown, !mark.always, let storage = textStorage else { return false }
        return mark.isTag((storage.string as NSString).substring(with: range))
    }

    /// The whole block (or blocks) a selection is in, from one block break to the next.
    private func blockSpan(around range: NSRange) -> NSRange {
        guard let storage = textStorage, storage.length > 0 else { return NSRange(location: 0, length: 0) }
        let text = storage.string as NSString
        func isBreak(_ index: Int) -> Bool { (storage.attribute(HBKey.sep, at: index, effectiveRange: nil) as? Bool) == true }
        var start = min(range.location, storage.length)
        var end = min(NSMaxRange(range), storage.length)
        while start > 0, !isBreak(start - 1) { start = text.paragraphRange(for: NSRange(location: start - 1, length: 0)).location }
        while end < storage.length {
            let line = text.paragraphRange(for: NSRange(location: end, length: 0))
            if isBreak(NSMaxRange(line) - 1) { end = NSMaxRange(line) - 1; break }
            end = NSMaxRange(line)
        }
        return NSRange(location: start, length: end - start)
    }

    /// Shows, as typed, the tags of every element the selection is in or touches, and leaves out again the
    /// ones it has left. Nil (reading, or a selection too long to be about one sentence) shows none.
    func showTags(at selection: NSRange?) {
        guard hasTags, let storage = textStorage, let layoutManager else { return }
        let selection = selection.flatMap { $0.length <= 4000 ? $0 : nil }
        // The blocks looked at last time (their tags may need putting away) and the ones the selection is in now.
        let before = NSIntersectionRange(tagScan, NSRange(location: 0, length: storage.length))
        var scans = before.length > 0 ? [blockSpan(around: before)] : []
        let here = selection.map(blockSpan)
        if let here {
            if let old = scans.first, NSIntersectionRange(old, here).length > 0 || old.location == here.location { scans = [NSUnionRange(old, here)] } else { scans.append(here) }
        }
        tagScan = here ?? NSRange(location: 0, length: 0)
        let found = scans.flatMap(tags)
        var changed: [NSRange] = []
        for tag in found {
            // An element runs from its opening tag to its closing one; a tag on its own is its element, with
            // the line break or picture the page shows after it.
            var span = tag.range
            if let partner = tag.mark.partner, let other = found.first(where: { $0.mark === partner }) {
                span = NSUnionRange(span, other.range)
            } else if NSMaxRange(span) < storage.length, storage.attribute(HBKey.shownForTag, at: NSMaxRange(span), effectiveRange: nil) != nil {
                span.length += 1
            }
            let show = !tag.mark.neverShow && (selection.map { $0.location <= NSMaxRange(span) && NSMaxRange($0) >= span.location } ?? false)
            guard tag.mark.shown != show else { continue }
            tag.mark.shown = show
            changed.append(tag.range)
        }
        for range in changed {
            layoutManager.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
            layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        }
        if !changed.isEmpty { needsDisplay = true }
    }

    /// Leaves the characters of a sentence's HTML tags out of the layout: they stay in the text, to be saved
    /// as written, and take no room on the page.
    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>, properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes charIndexes: UnsafePointer<Int>, font aFont: NSFont, forGlyphRange glyphRange: NSRange) -> Int {
        guard hasTags || !foldedRanges.isEmpty, glyphRange.length > 0, let storage = textStorage else { return 0 }
        let indexes = UnsafeBufferPointer(start: charIndexes, count: glyphRange.length)
        guard let first = indexes.min(), let last = indexes.max(), last < storage.length else { return 0 }
        var out = IndexSet()
        // A folded JSON object's characters, its line ends too: its lines get no height either (below).
        if !foldedRanges.isEmpty {
            let folded = indexes.filter(isFolded)
            if !folded.isEmpty {
                var changed = Array(UnsafeBufferPointer(start: props, count: glyphRange.length))
                for (offset, character) in indexes.enumerated() where isFolded(character) { changed[offset] = .null }
                layoutManager.setGlyphs(glyphs, properties: &changed, characterIndexes: charIndexes, font: aFont, forGlyphRange: glyphRange)
                return glyphRange.length
            }
        }
        guard hasTags else { return 0 }
        var index = first
        while index <= last {
            // A tag's characters are one run: its mark is its own.
            var run = NSRange()
            let mark = storage.attributes(at: index, effectiveRange: &run)[HBKey.tag] as? InlineTagMark
            if let mark, leftOut(mark, run) { out.insert(integersIn: run.location..<NSMaxRange(run)) }
            index = max(index + 1, NSMaxRange(run))
        }
        guard !out.isEmpty else { return 0 }
        let text = storage.string as NSString
        var changed = Array(UnsafeBufferPointer(start: props, count: glyphRange.length))
        // A line end inside a tag stays: the layout counts on every paragraph's last character.
        // The first left-out character straight after a line end is a zero-advancement control character instead
        // of `.null`: TextKit sweeps trailing `.null` glyphs past `\n` onto the preceding line fragment, which
        // drops that paragraph's `paragraphSpacing` and the next paragraph's `paragraphSpacingBefore`.
        for (offset, character) in indexes.enumerated() where out.contains(character) && text.character(at: character) != 10 {
            changed[offset] = (character > 0 && text.character(at: character - 1) == 10) ? .controlCharacter : .null
        }
        layoutManager.setGlyphs(glyphs, properties: &changed, characterIndexes: charIndexes, font: aFont, forGlyphRange: glyphRange)
        return glyphRange.length
    }

    /// Left-out tag characters anchored at a line's start take zero width and are never drawn.
    func layoutManager(_ layoutManager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction,
                       forControlCharacterAt charIndex: Int) -> NSLayoutManager.ControlCharacterAction {
        guard hasTags, let storage = textStorage, charIndex < storage.length,
              (storage.string as NSString).character(at: charIndex) != 10 else { return action }
        var run = NSRange()
        if let mark = storage.attribute(HBKey.tag, at: charIndex, effectiveRange: &run) as? InlineTagMark,
           leftOut(mark, run) {
            return .zeroAdvancement
        }
        return action
    }

    /// A folded JSON object's lines take no room.
    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
        guard !foldedRanges.isEmpty, glyphRange.length > 0, isFolded(layoutManager.characterIndexForGlyph(at: glyphRange.location)) else { return false }
        lineFragmentRect.pointee.size.height = 0
        lineFragmentUsedRect.pointee.size.height = 0
        baselineOffset.pointee = 0
        return true
    }

    /// A range of the page as it reads, without the HTML tags kept in its sentences, and where a stretch of
    /// that text is on the page.
    func readText(in range: NSRange) -> (text: String, onPage: (NSRange) -> NSRange) {
        guard let storage = textStorage else { return ("", { $0 }) }
        let text = storage.string as NSString
        guard hasTags else { return (text.substring(with: range), { NSRange(location: $0.location + range.location, length: $0.length) }) }
        // Each stretch between tags: where it starts in the text as read, and on the page.
        var pieces: [(read: Int, page: Int, length: Int)] = []
        let read = NSMutableString()
        var at = range.location
        func take(to end: Int) {
            guard end > at else { return }
            pieces.append((read.length, at, end - at))
            read.append(text.substring(with: NSRange(location: at, length: end - at)))
        }
        // A tag that shows as typed for good (a picture that can't be drawn, one typed into until it's no
        // tag) is text to read like any other.
        for tag in tags(in: range) where !tag.mark.always && tag.mark.isTag(text.substring(with: tag.range)) {
            take(to: tag.range.location)
            at = NSMaxRange(tag.range)
        }
        take(to: NSMaxRange(range))
        func place(_ offset: Int, end: Bool) -> Int {
            // The end of a match belongs to the stretch it finishes in, not the one that starts there.
            let piece = pieces.last { end ? $0.read < offset : $0.read <= offset } ?? pieces.first
            return piece.map { $0.page + min(offset - $0.read, $0.length) } ?? range.location
        }
        return (read as String, { found in
            let start = place(found.location, end: false)
            return NSRange(location: start, length: max(0, place(NSMaxRange(found), end: true) - start))
        })
    }

    private func notch(at point: NSPoint, color: NSColor) {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: point.x, y: point.y - 5))
        path.line(to: NSPoint(x: point.x + 8, y: point.y))
        path.line(to: NSPoint(x: point.x, y: point.y + 5))
        path.close()
        color.setFill()
        path.fill()
    }

    /// Flips the task box whose marker holds `index`, as a normal edit, so it's saved and undoable like typing.
    /// The pointer, the Toggle Task command and VoiceOver all come here. Only while editing.
    @discardableResult
    func toggleTask(atIndex index: Int) -> Bool {
        guard let storage = textStorage, let page, page.editing else { return false }
        guard index < storage.length,
              (storage.attribute(HBKey.marker, at: index, effectiveRange: nil) as? Int ?? 0) > 0,
              let checked = storage.attribute(HBKey.checked, at: index, effectiveRange: nil) as? Int, checked >= 0 else { return false }
        var prefix = NSRange(location: index, length: 0)
        _ = storage.attribute(HBKey.marker, at: index, longestEffectiveRange: &prefix, in: NSRange(location: 0, length: storage.length))
        let next = checked == 1 ? 0 : 1
        let updated = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: prefix))
        updated.addAttribute(HBKey.checked, value: next, range: NSRange(location: 0, length: updated.length))
        let box = (updated.string as NSString).range(of: "\u{FFFC}")
        guard box.location != NSNotFound else { return false }
        updated.addAttribute(.attachment, value: PageRenderer.checkbox(next == 1, theme: page.theme, size: Typography.body(page.zoom)), range: box)
        guard shouldChangeText(in: prefix, replacementString: updated.string) else { return true }
        storage.replaceCharacters(in: prefix, with: updated)
        didChangeText()
        return true
    }
}

/// A formula in a sentence, for VoiceOver: its LaTeX, as a display formula's block gives it.
final class InlineMathElement: NSAccessibilityElement {
    private weak var textView: HBTextView?
    let index: Int
    let latex: String

    init(textView: HBTextView, index: Int, latex: String) {
        self.textView = textView
        self.index = index
        self.latex = latex
        super.init()
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Math")
        setAccessibilityValue(latex)
        setAccessibilityParent(textView)
    }

    override func accessibilityFrame() -> NSRect {
        MainActor.assumeIsolated { textView?.screenRect(forCharacter: index) ?? .zero }
    }
}

/// A task box for VoiceOver: a checkbox, pressable while editing.
final class TaskBoxElement: NSAccessibilityElement {
    private weak var textView: HBTextView?
    private let index: Int

    private let checked: Bool
    private let label: String

    init(textView: HBTextView, index: Int, checked: Bool, label: String) {
        self.textView = textView
        self.index = index
        self.checked = checked
        self.label = label
        super.init()
        setAccessibilityRole(.checkBox)
        setAccessibilityValue(NSNumber(value: checked ? 1 : 0))
        setAccessibilityLabel(label.isEmpty ? "Task" : label)
        setAccessibilityParent(textView)
    }

    func matches(_ other: TaskBoxElement) -> Bool {
        index == other.index && checked == other.checked && label == other.label
    }

    /// Whether the page still has this box where it was. VoiceOver can hold on to an element after the
    /// text changes, and a stale one mustn't reach whatever task moved into its place.
    /// The box's checked state now, or nil once it's gone.
    private var current: Bool? {
        MainActor.assumeIsolated { textView?.currentTaskBoxes().first { $0.index == index && $0.label == label }?.checked }
    }

    override func accessibilityValue() -> Any? { current.map { NSNumber(value: $0 ? 1 : 0) } }

    override func accessibilityFrame() -> NSRect {
        guard current != nil else { return .zero }
        return MainActor.assumeIsolated { textView?.screenRect(forCharacter: index) ?? .zero }
    }

    override func isAccessibilityEnabled() -> Bool {
        current != nil && MainActor.assumeIsolated { textView?.page?.editing == true }
    }

    override func accessibilityPerformPress() -> Bool {
        guard current != nil else { return false }
        return MainActor.assumeIsolated { textView?.toggleTask(atIndex: index) ?? false }
    }
}

@MainActor
struct PageRepresentable: NSViewRepresentable {
    @ObservedObject var page: PageController

    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = PageColumn(size: NSSize(width: 640, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        layout.addTextContainer(container)
        let text = HBTextView(frame: .zero, textContainer: container)
        text.isRichText = true
        text.isEditable = false
        text.isSelectable = true
        text.allowsUndo = false
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticLinkDetectionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticDataDetectionEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isGrammarCheckingEnabled = false
        // The least side margin: the column sets the rest for the page's width (`fitColumn`, `HBMetrics.pageMargin`).
        text.textContainerInset = NSSize(width: 16, height: 36)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.delegate = context.coordinator
        text.minSize = NSSize(width: 0, height: 0)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.setAccessibilityLabel("Page")
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = true
        scroll.documentView = text
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.resized), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        context.coordinator.textView = text
        page.attach(text)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(page: page) }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let page: PageController
        weak var textView: HBTextView?
        init(page: PageController) { self.page = page }
        func textDidChange(_ notification: Notification) { page.textDidChange() }
        func textViewDidChangeSelection(_ notification: Notification) {
            page.selectionChanged()
            page.updateSlash()
        }
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool { page.open(link) }
        func textView(_ textView: NSTextView, shouldChangeTypingAttributes oldTypingAttributes: [String: Any], toAttributes newTypingAttributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
            page.typingAttributes(proposed: newTypingAttributes)
        }
        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if page.slashKey(commandSelector) { return true }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) { return page.leaveCode() }
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                return page.handleNewline()
            }
            if commandSelector == #selector(NSResponder.insertTab(_:)) { return page.shiftListItem(by: 1) }
            if commandSelector == #selector(NSResponder.insertBacktab(_:)) { return page.shiftListItem(by: -1) }
            if commandSelector == #selector(NSResponder.deleteBackward(_:)) { return page.backspaceAtBlockStart() }
            return false
        }
        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString text: String?) -> Bool {
            guard page.userMayEdit else { return false }
            page.markUserEdit()
            page.noteEdit(range, added: (text as NSString?)?.length ?? range.length)
            return true
        }
        @objc func resized(_ note: Notification) {
            guard page.slashList != nil else { return }
            // The clip changes size before the page has rewrapped to its new width.
            DispatchQueue.main.async { [weak page] in page?.placeSlash() }
        }
        @objc func scrolled(_ note: Notification) {
            guard let view = note.object as? NSClipView else { return }
            if page.slashList != nil { page.placeSlash() }
            let moved = view.bounds.origin.y > 2
            if page.scrolled != moved { page.scrolled = moved }
            page.updateCurrentHeading()
            if page.editing, let textView, textView.isContinuousSpellCheckingEnabled {
                textView.scheduleVisibleSpellCheck(delay: 0.15)
            }
        }
    }
}
