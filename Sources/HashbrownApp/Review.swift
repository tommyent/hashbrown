import AppKit
import SwiftUI


struct GitCommit: Identifiable, Equatable {
    let hash: String
    let date: Date
    let author: String
    let subject: String
    let path: String
    var id: String { hash }
    var shortHash: String { String(hash.prefix(7)) }
}

struct ReviewEdit: Identifiable, Equatable {
    let id: String
    let anchorID: String
    let before: String
    let after: String

    /// What the edit's card shows: the words that changed or, where the words read the same and the Markdown
    /// doesn't (a table's cells, a link's address, backticks), the lines of Markdown that changed. Lines that are
    /// only blank say so, since there'd be nothing to see.
    var shown: (before: String, after: String, source: Bool) {
        let words = ReviewWords.summary(before: before, after: after)
        guard words.0.isEmpty, words.1.isEmpty, before != after else { return (words.0, words.1, false) }
        // A block that's new or gone has no lines on that side, not one empty line.
        let old = before.isEmpty ? [] : before.components(separatedBy: "\n"), new = after.isEmpty ? [] : after.components(separatedBy: "\n")
        var gone = Set<Int>(), came = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): gone.insert(offset)
            case .insert(let offset, _, _): came.insert(offset)
            }
        }
        func lines(_ picked: [String]) -> String {
            guard !picked.isEmpty, picked.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return picked.joined(separator: "\n") }
            return picked.count == 1 ? "(blank line)" : "(\(picked.count) blank lines)"
        }
        return (lines(old.indices.filter(gone.contains).map { old[$0] }), lines(new.indices.filter(came.contains).map { new[$0] }), true)
    }
}

enum ReviewKey {
    static let added = NSAttributedString.Key("HBReviewAdded")
    static let removed = NSAttributedString.Key("HBReviewRemoved")
}

/// Git, asked from the command line. Every call can block, so they're made off the main thread.
enum Git {
    /// Whether git can run (`GitTool`, which the folder scan uses too).
    static var available: Bool { GitTool.available }

    static func run(_ arguments: [String], in folder: URL) -> Data? {
        GitTool.run(arguments, in: folder)
    }

    /// The top folder of the repository holding `folder`, if it's in one.
    static func root(of folder: URL) -> URL? {
        guard let data = run(["rev-parse", "--show-toplevel"], in: folder) else { return nil }
        let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : URL(fileURLWithPath: path, isDirectory: true)
    }

    /// The file as it was last committed. Nil outside a repository, and for a file that hasn't been committed.
    static func head(of file: URL) -> String? {
        run(["show", "HEAD:./" + file.lastPathComponent], in: file.deletingLastPathComponent()).map(FilePrep.decode)
    }

    /// The last commit, read once: its repository, the file's text in it, and (if asked) the file's versions up to
    /// it. All from one resolved commit, so a commit landing meanwhile can't put one in the text and another at the
    /// top of the list. Called off the main thread.
    static func snapshot(of file: URL, listing: Bool) -> (root: URL?, text: String?, commits: [GitCommit]?, revision: String?) {
        let folder = file.deletingLastPathComponent()
        let root = root(of: folder)
        guard root != nil, let data = run(["rev-parse", "--verify", "-q", "HEAD^{commit}"], in: folder),
              case let revision = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), isObjectID(revision) else {
            return (root, nil, listing ? [] : nil, nil)
        }
        let text = run(["show", "\(revision):./" + file.lastPathComponent], in: folder).map(FilePrep.decode)
        return (root, text, listing ? history(of: file, from: revision) : nil, revision)
    }

    /// The file's versions, including its earlier name if it was renamed. Called off the main thread.
    /// Each commit that changed it, once, merges too: a merge is compared with its first parent, so one that
    /// resolved a conflict, or brought a branch's change in, is a version of its own (without, `--name-only`
    /// names no file for a merge and it was left out, so the newest listed commit wasn't always HEAD's text).
    /// Each version keeps the name the file has in that commit, as git wrote it (`-z`: no quoting of other
    /// characters), so every row can be read back.
    /// `revision` (a checked object ID) is where the list starts; without one, HEAD as it is when git reads it.
    static func history(of file: URL, from revision: String? = nil) -> [GitCommit] {
        guard let root = root(of: file.deletingLastPathComponent()) else { return [] }
        let path = file.resolvingSymlinksInPath().path
        let rootPath = root.resolvingSymlinksInPath().path
        if let revision, !isObjectID(revision) { return [] }
        guard path.hasPrefix(rootPath + "/"),
              let data = run(["log", "--follow", "--diff-merges=first-parent", "--format=%H%x00%aI%x00%an%x00%s", "--name-status", "-z"]
                             // Literal: git reads a name as a pattern, and `draft[1].md` also matched `draft1.md`.
                             + (revision.map { [$0] } ?? []) + ["--", ":(literal)" + String(path.dropFirst(rootPath.count + 1))], in: root) else { return [] }
        let date = ISO8601DateFormatter()
        var commits: [GitCommit] = []
        // Every field ends with a NUL, which no name or subject can hold: a commit's four fields, then a newline and
        // the file's status, then its name (two names for a rename). Names are kept byte for byte.
        let fields = String(decoding: data, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var index = 0
        while index + 5 < fields.count {
            let (hash, author, subject) = (fields[index], fields[index + 2], fields[index + 3])
            guard isObjectID(hash), let at = date.date(from: fields[index + 1]),
                  let (status, names, next) = entry(fields, at: index + 4, separated: true) else { break }
            index = next
            var name = names[names.count - 1]
            // On a branch that was merged, the commit that renamed the file shows as deleting the name being
            // followed: the file is there under the name that commit gave it. Truly gone, there's nothing to show.
            if status == "D" {
                guard let renamed = renamed(name, at: hash, in: root) else { continue }
                name = renamed
            }
            commits.append(GitCommit(hash: hash, date: at, author: author, subject: subject, path: name))
        }
        return commits
    }

    /// One `--name-status -z` entry starting at `index`: its status, its names (two for a rename or copy) and where
    /// the next field is. After a commit's own fields, git puts a newline before the status (`separated`): only that
    /// is taken off, never anything from a name.
    private static func entry(_ fields: [String], at index: Int, separated: Bool) -> (String, [String], Int)? {
        guard index < fields.count else { return nil }
        var status = fields[index]
        if separated {
            guard status.hasPrefix("\n") else { return nil }
            status.removeFirst()
        }
        guard let kind = status.first, kind.isUppercase else { return nil }
        let count = kind == "R" || kind == "C" ? 2 : 1
        guard index + count < fields.count else { return nil }
        return (status, Array(fields[(index + 1)...(index + count)]), index + count + 1)
    }

    /// A commit's full object name, as git prints it (SHA-1 or SHA-256): checked before it's handed back to git.
    static func isObjectID(_ text: String) -> Bool {
        (text.count == 40 || text.count == 64) && text.allSatisfy { $0.isASCII && $0.isHexDigit && !$0.isUppercase }
    }

    /// The name a commit gave the file it renamed from `old`, compared with its first parent.
    private static func renamed(_ old: String, at hash: String, in root: URL) -> String? {
        guard isObjectID(hash),
              let data = run(["show", "-M", "--diff-merges=first-parent", "--name-status", "-z", "--format=", hash], in: root) else { return nil }
        var fields = String(decoding: data, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        // An empty format leaves a newline before the first status, if anything.
        if fields.first?.hasPrefix("\n") == true { fields[0].removeFirst() }
        var index = 0
        while let (status, names, next) = entry(fields, at: index, separated: false) {
            if status.hasPrefix("R") || status.hasPrefix("C"), names[0] == old { return names[1] }
            index = next
        }
        return nil
    }

    static func version(of file: URL, at commit: GitCommit) -> String? {
        guard isObjectID(commit.hash), let root = root(of: file.deletingLastPathComponent()) else { return nil }
        return run(["show", "\(commit.hash):\(commit.path)"], in: root).map(FilePrep.decode)
    }

    /// The marks for every repository a folder scan came across, asked several at a time: each is a process
    /// of its own, and starting it is most of what it costs.
    static func status(of roots: [URL], json: Bool = false, html: Bool = false) -> [String: Character] {
        let lock = NSLock()
        var all: [String: Character] = [:]
        DispatchQueue.concurrentPerform(iterations: roots.count) { index in
            let found = status(of: roots[index], json: json, html: html)
            lock.withLock { all.merge(found) { _, new in new } }
        }
        return all
    }

    /// The Markdown files (and JSON files, if asked) that differ from the last commit, by path: "M" changed,
    /// "A" added, "U" not yet tracked.
    static func status(of root: URL, json: Bool = false, html: Bool = false) -> [String: Character] {
        let patterns = ["*.md", "*.markdown", "*.mdown", "*.mkd", "*.mkdn", "*.qmd"] + (json ? ["*.json"] : []) + (html ? ["*.html", "*.htm"] : [])
        guard let data = run(["status", "--porcelain=v1", "-z", "--untracked-files=all", "--"] + patterns, in: root) else { return [:] }
        var result: [String: Character] = [:]
        var entries = String(decoding: data, as: UTF8.self).split(separator: "\0", omittingEmptySubsequences: true)[...]
        while let entry = entries.popFirst() {
            guard entry.count > 3 else { continue }
            let code = entry.prefix(2)
            // A rename is followed by the name it had before.
            if code.contains("R") || code.contains("C") { _ = entries.popFirst() }
            if code.contains("D") { continue }
            let path = root.appendingPathComponent(String(entry.dropFirst(3))).standardizedFileURL.path
            result[path] = code == "??" ? "U" : code.contains("A") ? "A" : "M"
        }
        return result
    }
}

/// How a block differs from the last commit.
enum BlockChange {
    case added, modified
}

/// What Check Links found.
struct LinkReport: Equatable, Sendable {
    let id = UUID()
    var issues: [LinkIssue] = []
    var files = 1
    var total = 0
    var webLinks: [DocumentLink] = []
    var web: Int { webLinks.count }
    var checkingFiles = false
    var checkedWeb = false
    var checkingWeb = false

    static func scan(_ document: MDDocument, current: URL?, scope: WikiScope) -> LinkReport {
        var report = LinkReport()
        var headings: [String: Set<String>] = [:]
        var pending: [(URL?, [DocumentLink], Set<String>)] = []
        var workspace: WikiFiles?
        var nearby: (base: URL?, notes: WikiFiles)?

        func enqueue(_ page: MDDocument, source: URL?, path: String?) {
            let anchors = LinkCheck.anchors(in: page)
            if let path { headings[path] = anchors }
            var links = LinkCheck.links(in: page)
            if let source {
                report.files += 1
                var previous: Int?
                var start: String.Index?
                var line = 0
                for i in links.indices {
                    let link = links[i]
                    links[i].source = source
                    guard let block = page.sources[page.blocks[link.block].id] else { continue }
                    if previous != link.block {
                        previous = link.block
                        start = block.raw.startIndex
                        line = block.line
                    }
                    let range = (start ?? block.raw.startIndex)..<block.raw.endIndex
                    // As a link writes them first: the words or the address alone may also be in the text before it.
                    let written = link.target.hasPrefix("[[") ? [] : ["](" + link.target, "](<" + link.target, "=\"" + link.target, "[" + link.text]
                    if let match = (written + [link.target, link.text]).lazy.compactMap({ block.raw.range(of: $0, range: range) }).first {
                        line += block.raw[range.lowerBound..<match.lowerBound].filter { $0 == "\n" }.count
                        start = match.upperBound
                    }
                    links[i].line = line
                }
            }
            pending.append((source?.deletingLastPathComponent() ?? scope.base, links, anchors))
        }

        // Seed the visited files with the live page. A backlink must never replace its edits with the saved copy.
        enqueue(document, source: nil, path: current.map(FolderScan.real))
        while let (base, links, own) = pending.popLast(), !Task.isCancelled {
            report.total += links.count
            for link in links {
                if Task.isCancelled { break }
                if LinkCheck.isWeb(link.target) {
                    report.webLinks.append(link)
                    continue
                }
                if link.target.hasPrefix("[["), nearby == nil || nearby?.base != base {
                    let known = workspace ?? scope.workspaceNotes()
                    workspace = known
                    nearby = (base, scope.notes(beside: base, workspace: known))
                }
                let problem = LinkCheck.check(link.target, base: base, own: own, wikiFiles: nearby?.notes) { file, heading, line in
                    if link.image || !FilePrep.detect(filename: file.lastPathComponent).isMarkdown {
                        return line.flatMap { LinkCheck.lineProblem($0, in: file) }
                    }
                    let path = FolderScan.real(file)
                    if headings[path] == nil {
                        let url = URL(fileURLWithPath: path)
                        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                            return "Couldn’t check links in \(file.lastPathComponent)"
                        }
                        let page = MDDocument.parse(FilePrep.decode(data))
                        // A folder hidden from the sidebar is still there to link to; its notes aren't followed.
                        if scope.containsHidden(path) { headings[path] = LinkCheck.anchors(in: page) } else { enqueue(page, source: url, path: path) }
                    }
                    if let line { return LinkCheck.lineProblem(line, in: file) }
                    guard let heading else { return nil }
                    return LinkCheck.headingProblem(heading, in: file, anchors: headings[path]!)
                }
                if let problem { report.issues.append(LinkIssue(link: link, problem: problem)) }
            }
        }
        return report
    }
}

/// The history panel's words that count things.
enum HistoryText {
    /// "1 edit", "2 edits".
    static func count(_ number: Int, _ noun: String) -> String { "\(number) \(noun)\(number == 1 ? "" : "s")" }
}

extension PageController {
    /// The version the page is compared with, as the history lists it: the one whose text is loaded, or the last
    /// commit, the list's first (`refreshHead` reads the list again with HEAD's text while the history shows).
    var comparisonCommit: GitCommit? { loadedBase ?? historyCommits.first }
    /// Whether the page is compared with the last commit (what's uncommitted), not an older version picked in the history.
    var comparingWithLastCommit: Bool { loadedBase == nil || loadedBase?.hash == historyCommits.first?.hash }

    /// The edit card's title: the section the edit is in and what changed there, as "Eligibility wording" or
    /// "Pricing table". Before the first heading, what changed alone.
    func editTitle(_ edit: ReviewEdit) -> String {
        let blocks = document.blocks
        let at = blocks.firstIndex { $0.id.uuidString == edit.anchorID } ?? blocks.count
        // A block that's gone stood just before the one it's anchored to; any other edit is that block.
        let block = edit.after.isEmpty ? MDDocument.parse(edit.before).blocks.first : (blocks.indices.contains(at) ? blocks[at] : nil)
        let section = blocks[..<(edit.after.isEmpty ? at : min(at + 1, blocks.count))].last {
            if case .heading = $0 { return true } else { return false }
        }
        let what: String
        switch block {
        case .table?: what = "table"
        case .code?: what = "code"
        case .heading?: what = "heading"
        case .image?: what = "picture"
        case .math?: what = "formula"
        case .html?: what = "HTML"
        default: what = "wording"
        }
        guard let name = section.map({ $0.plainText.trimmingCharacters(in: .whitespaces) }), !name.isEmpty else {
            return what.prefix(1).uppercased() + what.dropFirst()
        }
        return "\(name) \(what)"
    }

    func historyDisplay(_ rendered: NSAttributedString) -> NSAttributedString {
        guard showHistory, !editing, !reviewEdits.isEmpty else { return rendered }
        let result = NSMutableAttributedString(attributedString: rendered)
        let ranges = Dictionary(uniqueKeysWithValues: MarkdownBridge.shown(in: rendered).order.map { ($0.id, $0.range) })
        let blocks = Dictionary(uniqueKeysWithValues: document.blocks.map { ($0.id.uuidString, $0) })
        // From the page's end back, so the ranges still to come stay where `rendered` has them. At one block, its own
        // change before what was removed ahead of it: the removed text goes in at the block's start, and the block's
        // own words were otherwise looked for where that text now stood (the paragraph came out twice, run together).
        let ordered = reviewEdits.enumerated().sorted { a, b in
            let (x, y) = (ranges[a.element.anchorID]?.location ?? .max, ranges[b.element.anchorID]?.location ?? .max)
            if x != y { return x > y }
            if a.element.after.isEmpty != b.element.after.isEmpty { return !a.element.after.isEmpty }
            return a.offset > b.offset
        }
        // Removed text, with the block beside it's other attributes but the look of its own kind (a paragraph, or a
        // heading of its level): before the next heading, it took that heading's size.
        func removed(_ markdown: String, at index: Int, ending: String = "") -> NSAttributedString {
            var attrs = result.attributes(at: index, effectiveRange: nil)
            var level = 0
            if case .heading(_, let own, _)? = MDDocument.parse(markdown).blocks.first { level = own }
            let look = PageRenderer.typing(level: level, quote: false, theme: theme, zoom: zoom)
            attrs[.font] = look[.font]
            attrs[.paragraphStyle] = look[.paragraphStyle]
            return ReviewWords.mark(ReviewWords.plain(markdown) + ending, attributes: attrs, color: theme.calloutColor(.caution), key: ReviewKey.removed)
        }
        for edit in ordered.map(\.element) {
            guard let blockRange = ranges[edit.anchorID], let block = blocks[edit.anchorID] else { continue }
            let current = block.plainText
            if edit.after.isEmpty {
                result.insert(removed(edit.before, at: min(blockRange.location, result.length - 1), ending: "\n"), at: blockRange.location)
            } else if case .list = block {
                // Its bullets and numbers stand between the items' words, so it's compared as the page shows it, the
                // markers left alone (the whole list went unmarked, its text not found).
                let text = rendered.string as NSString
                var length = blockRange.length
                while length > 0, text.character(at: blockRange.location + length - 1) == 0x0A { length -= 1 }
                let textRange = NSRange(location: blockRange.location, length: length)
                result.replaceCharacters(in: textRange, with: ReviewWords.diff(before: ReviewWords.compared(edit.before), current: rendered.attributedSubstring(from: textRange), theme: theme))
            } else if case .table(let id, _, let header, let rows) = block {
                // The cells that changed, in the table's own view: the page holds the table as one character.
                guard case .table(_, _, let oldHeader, let oldRows)? = MDDocument.parse(edit.before).blocks.first else { continue }
                let cells = ReviewWords.changedCells(old: (oldHeader, oldRows), new: (header, rows))
                widgets.liveViews.lazy.compactMap { $0 as? TableBlockView }.first { $0.blockID == id }?.markChanged(cells)
            } else if !current.isEmpty {
                let blockText = (rendered.string as NSString).substring(with: blockRange)
                let local = (blockText as NSString).range(of: current)
                guard local.location != NSNotFound else { continue }
                let textRange = NSRange(location: blockRange.location + local.location, length: local.length)
                let piece = rendered.attributedSubstring(from: textRange)
                result.replaceCharacters(in: textRange, with: ReviewWords.diff(before: ReviewWords.plain(edit.before), current: piece, theme: theme))
            }
        }
        // What went from the end of the file, after it in the order it stood, a line each. (Done with the others, these
        // came out in reverse order and run together: "Second deleted paragraph.First deleted paragraph.")
        for edit in reviewEdits where edit.anchorID.isEmpty && !edit.before.isEmpty && result.length > 0 {
            if !result.string.hasSuffix("\n") {
                result.append(NSAttributedString(string: "\n", attributes: result.attributes(at: result.length - 1, effectiveRange: nil)))
            }
            result.append(removed(edit.before, at: result.length - 1))
        }
        return result
    }

    func toggleHistory() {
        guard kind == .markdown, canCompare else { return }
        showHistory.toggle()
        if showHistory {
            showChat = false
            setEditing(false)
            showDiff = false
            showSource = false
            // The list and the last commit's text together, from one commit (a commit made since the page last read
            // HEAD would otherwise be checked over the older text).
            if tracked {
                historyLoading = true
                refreshHead()
            }
        }
        compareWithHead()
        if !showHistory {
            rebuild()
            releaseBase()
        }
    }

    /// Back to the last commit once nothing shows the picked version: the history panel and the Compare pane opened
    /// from it (Compare with Selected Version) have both closed, or Edit went on. The margin, the change count and
    /// Compare then speak of the last commit again, as their names say.
    func releaseBase(evenIfShown: Bool = false) {
        if selectedLocalID != nil, evenIfShown || (!showHistory && !showDiff) { selectLocal(nil) }
        guard selectedBase != nil, evenIfShown || (!showHistory && !showDiff) else { return }
        selectedBase = nil
        refreshHead()
    }

    /// What the Compare pane says above its lines: what it compares the page with.
    /// It names the version whose text the lines are from, and no version until its details are known: the list can
    /// be older than a text read since, and it named the commit before. A list read from the commit the text is from
    /// starts with that text's version, also when the last commit left the file alone (its hash isn't the version's).
    var comparisonHeader: String {
        if let localReview { return localReview }
        let commit = loadedBase ?? (historyRevision != nil && historyRevision == headRevision ? historyCommits.first : nil)
        guard let commit else { return "Working copy vs the last commit" }
        return "Working copy vs \(commit.shortHash) · \(commit.subject)"
    }

    /// The toolbar's ± is on while the history or the Compare pane shows, and turns off whichever does.
    var showingChanges: Bool { showHistory || showDiff }
    var canCompare: Bool { tracked || localReview != nil }

    func toggleChangesView() {
        if showDiff { toggleDiff() } else { toggleHistory() }
    }

    /// What the Compare pane is called: the version whose text it compares the page with, not one still loading.
    var comparisonTitle: String {
        localReview ?? loadedBase.map { "Changes since \($0.shortHash)" } ?? "Changes since the last commit"
    }

    func selectHistory(_ commit: GitCommit?) {
        guard let file = fileURL else { return }
        selectedBase = commit
        if let commit {
            historyLoading = true
            Task {
                let text = await Task.detached { Git.version(of: file, at: commit) }.value
                guard self.fileURL == file, self.selectedBase == commit else { return }
                self.historyLoading = false
                guard let text else { return }
                self.headText = text
                self.headRevision = commit.hash
                self.loadedBase = commit
                self.headBlocks = MDDocument.parse(text).visibleBlocks.map { MarkdownSerializer.serialize([$0]) }
                self.compareWithHead()
            }
        } else {
            refreshHead()
        }
    }

    /// Steps through the same changed blocks and removal marks drawn in the margin.
    @discardableResult
    func jumpToChange(_ direction: Int) -> Int? {
        guard kind == .markdown, let textView else { return nil }
        var targets = shown.order.filter { changes[$0.id] != nil || removedBefore.contains($0.id) }.map { $0.range.location }
        if removedAtEnd { targets.append(textView.string.utf16.count) }
        targets = Array(Set(targets)).sorted()
        guard !targets.isEmpty else { return nil }
        let caret = textView.selectedRange().location
        let continuing = changeNavigationTarget == caret
        let next = direction >= 0
            ? (targets.first { continuing ? $0 > caret : $0 >= caret } ?? targets[0])
            : (targets.last { continuing ? $0 < caret : $0 <= caret } ?? targets[targets.count - 1])
        changeNavigationTarget = next
        let range = NSRange(location: next, length: 0)
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
        if next < textView.string.utf16.count { flash(changedRun(at: next)) }
        if showHistory, let index = reviewEdits.firstIndex(where: { edit in
            shown.order.first { $0.id == edit.anchorID }?.range.location == next
        }) { selectedReviewEdit = index }
        return next
    }

    /// What the current-change highlight covers in the block starting at `location`: the words the history marks
    /// there, or else the words that differ from the version compared with, or else its first line, after a list's
    /// bullet. (It was the block's first character, which in a list is the bullet.)
    func changedRun(at location: Int) -> NSRange {
        let first = NSRange(location: location, length: 1)
        guard let storage = textView?.textStorage, let entry = shown.order.first(where: { $0.range.location == location }) else { return first }
        let text = storage.string as NSString
        var block = entry.range
        while block.length > 0, text.character(at: NSMaxRange(block) - 1) == 0x0A { block.length -= 1 }
        guard block.length > 0, NSMaxRange(block) <= storage.length else { return first }
        func marked(_ at: Int) -> Bool {
            storage.attribute(ReviewKey.added, at: at, effectiveRange: nil) != nil || storage.attribute(ReviewKey.removed, at: at, effectiveRange: nil) != nil
        }
        func blank(_ at: Int) -> Bool { CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(text.character(at: at)) ?? " ") }
        // The earliest of: the history's marks, from the first marked character that isn't a space, along the line;
        // the first words that differ from the version compared with; a task whose box was ticked or cleared.
        var found: [NSRange] = []
        if let start = (block.location..<NSMaxRange(block)).first(where: { marked($0) && !blank($0) }) {
            var end = start
            while end + 1 < NSMaxRange(block), marked(end + 1), text.character(at: end + 1) != 0x0A { end += 1 }
            found.append(NSRange(location: start, length: end - start + 1))
        }
        if let edit = reviewEdits.first(where: { $0.anchorID == entry.id && !$0.after.isEmpty && !$0.before.isEmpty }) {
            if let words = ReviewWords.firstChange(before: ReviewWords.compared(edit.before), current: storage.attributedSubstring(from: block)) {
                found.append(NSRange(location: block.location + words.location, length: words.length))
            }
            if let task = tickedTask(in: block, of: storage, before: edit.before) { found.append(task) }
        }
        if let earliest = found.min(by: { $0.location < $1.location }) { return earliest }
        var start = block.location
        while start < NSMaxRange(block), storage.attribute(HBKey.marker, at: start, effectiveRange: nil) != nil { start += 1 }
        guard start < NSMaxRange(block) else { return first }
        let line = text.lineRange(for: NSRange(location: start, length: 0))
        var end = min(NSMaxRange(line), NSMaxRange(block))
        while end > start + 1, text.character(at: end - 1) == 0x0A { end -= 1 }
        return NSRange(location: start, length: end - start)
    }

    /// The words of the first task in a list whose box was ticked or cleared since `before`, its items matched by their
    /// words. A box isn't a word, so a change to one alone left the highlight on the list's first item.
    private func tickedTask(in block: NSRange, of storage: NSTextStorage, before: String) -> NSRange? {
        guard case .list(_, _, _, let items)? = MDDocument.parse(before).blocks.first else { return nil }
        func flat(_ list: [MDListItem]) -> [(words: String, checked: Bool?)] {
            list.flatMap { item in
                [(item.inlines.plain, item.checked)] + item.children.flatMap { child -> [(words: String, checked: Bool?)] in
                    if case .list(_, _, _, let nested) = child { return flat(nested) } else { return [] }
                }
            }
        }
        let was = flat(items)
        let text = storage.string as NSString
        // On the page each item starts with its marker, and its words run to the end of its line.
        var now: [(words: String, checked: Bool?, range: NSRange)] = []
        storage.enumerateAttribute(HBKey.marker, in: block) { value, run, _ in
            guard value != nil else { return }
            let checked = storage.attribute(HBKey.checked, at: run.location, effectiveRange: nil) as? Int ?? -1
            let line = text.lineRange(for: NSRange(location: NSMaxRange(run), length: 0))
            var end = min(NSMaxRange(line), NSMaxRange(block))
            while end > NSMaxRange(run), text.character(at: end - 1) == 0x0A { end -= 1 }
            let words = NSRange(location: NSMaxRange(run), length: end - NSMaxRange(run))
            now.append((text.substring(with: words), checked < 0 ? nil : checked == 1, words))
        }
        var removed = Set<Int>(), added = Set<Int>()
        for change in now.map(\.words).difference(from: was.map(\.words)) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        var i = 0
        for j in now.indices where !added.contains(j) {
            while removed.contains(i) { i += 1 }
            if i < was.count, was[i].checked != now[j].checked { return now[j].range }
            i += 1
        }
        return nil
    }

    /// Every edit comes through here (the document's didSet). The margin's change bars and the marks on broken
    /// links follow a moment later, so they don't run on every keystroke.
    func documentChanged() {
        reviewWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.compareWithHead()
            self?.markLinks()
        }
        reviewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    /// The notice counts only this rewrite. The margin and Compare keep the earlier starting point.
    func reloadedFromDisk(previous: String) {
        // Only counted here, so only a short run is matched with what it became (up to 20 lines rewritten into 20):
        // a small edit counts as Compare shows it, and a long run costs nothing more. With every run matched, a
        // file rewritten in 10 long runs held the window for 0.4 s; with none, an item reworded with its blank line
        // moved across it counted as two changes.
        let lines = LineDiff.lines(old: previous, new: sourceText, context: 0, pairLimit: 400)
        // A change is a run of changed lines; the unchanged lines between them are each a gap.
        let runs = lines.indices.filter { lines[$0].kind != .gap && ($0 == 0 || lines[$0 - 1].kind == .gap) }.count
        reloadNotice = runs
    }


    func refreshHead() {
        guard kind == .markdown, let file = fileURL else {
            localHistory = nil
            headBlocks = nil
            headText = nil
            headRevision = nil
            loadedBase = nil
            repoRoot = nil
            if tracked { tracked = false }
            compareWithHead()
            return
        }
        // The list too while the history or the Compare pane shows: the pane's header names the last commit.
        let listing = (showHistory || showDiff) && localHistory == nil
        headRequest += 1
        let request = headRequest
        let needsHistory = localHistory == nil && !lossy
        Task {
            let (snapshot, lookup) = await Task.detached {
                let snapshot = Git.snapshot(of: file, listing: listing)
                let history = needsHistory && snapshot.text == nil ? Result { try PageMemory(file).history() } : nil
                return (snapshot, history)
            }.value
            let (root, head, commits, revision) = snapshot
            guard file == self.fileURL, request == self.headRequest else { return }
            self.repoRoot = root
            if self.tracked != (head != nil) { self.tracked = head != nil }
            if let commits, self.showHistory || self.showDiff {
                if commits != self.historyCommits { self.historyCommits = commits }
                self.historyRevision = revision
                self.historyLoading = false
            }
            if head != nil {
                self.localHistory = nil
                self.pendingHistory = LocalHistory()
                self.selectedLocalID = nil
                self.localBase = self.lastDiskText
            } else if let lookup, self.localHistory == nil {
                self.historyUnreadable = false
                switch lookup {
                case .success(let history):
                    self.beginLocalHistory(history, file: file)
                case .failure(let error):
                    // Never replace an archive we couldn't read.
                    self.historyUnreadable = true
                    self.localHistory = LocalHistory(enabled: false)
                    NSApp.presentError(error)
                }
            }
            guard self.selectedBase == nil else { return }
            let base = head ?? self.pickedVersion?.text ?? self.localBase
            if self.headText != base { self.headBlocks = nil }
            self.headText = base
            self.headRevision = revision
            self.loadedBase = nil
            self.compareWithHead()
        }
    }

    /// Marks the blocks that aren't in the committed version (added), stand where a different one stood
    /// (modified), or follow one that's gone.
    func compareWithHead() {
        var changes: [String: BlockChange] = [:]
        var removedBefore: Set<String> = []
        var removedAtEnd = false
        var edits: [ReviewEdit] = []
        let comparing = (showChanges || showHistory) && kind == .markdown && (localReview == nil || sourceText != headText)
        if comparing, headBlocks == nil, let headText {
            headBlocks = MDDocument.parse(headText).visibleBlocks.map { MarkdownSerializer.serialize([$0]) }
        }
        if comparing, let old = headBlocks {
            let blocks = document.visibleBlocks
            let new = blocks.map { MarkdownSerializer.serialize([$0]) }
            var removed = Set<Int>()
            var added = Set<Int>()
            for change in new.difference(from: old) {
                switch change {
                case .remove(let offset, _, _): removed.insert(offset)
                case .insert(let offset, _, _): added.insert(offset)
                }
            }
            func words(_ text: String) -> Set<Substring> { Set(text.split { !$0.isLetter && !$0.isNumber }) }
            var i = 0
            var j = 0
            while i < old.count || j < new.count {
                guard removed.contains(i) || added.contains(j) else {
                    i += 1
                    j += 1
                    continue
                }
                // One run of changes: the blocks that went and the blocks that came in their place. A new block
                // that shares words with one that went is that block, changed; the rest are new, or gone.
                var gone: [Int] = []
                var came: [Int] = []
                while removed.contains(i) { gone.append(i); i += 1 }
                while added.contains(j) { came.append(j); j += 1 }
                // As in LineDiff, leave large rewrites as removals and additions.
                let pair = gone.count * came.count <= LineDiff.pairLimit
                let candidates = pair && !gone.isEmpty ? came.map { words(new[$0]) } : []
                var matched = Set<Int>()
                // The furthest block on the page that one of the run's earlier blocks became.
                var reached: Int?
                for index in gone {
                    let before = candidates.isEmpty ? [] : words(old[index])
                    var match: Int?
                    var best = gone.count == 1 && came.count == 1 ? -1 : 0
                    for offset in candidates.indices where !matched.contains(came[offset]) {
                        let score = before.intersection(candidates[offset]).count
                        if score > best {
                            best = score
                            match = came[offset]
                        }
                    }
                    if let match {
                        let id = blocks[match].id.uuidString
                        changes[id] = .modified
                        matched.insert(match)
                        reached = max(reached ?? match, match)
                        edits.append(ReviewEdit(id: "old-\(index)", anchorID: id, before: old[index], after: new[match]))
                    // Gone: marked where it stood, after what the blocks before it became, so before the next block that
                    // came after those, or the one after the run (it was marked before the run's first block, at the
                    // top of a section whose last line went).
                    } else if let after = came.first(where: { $0 > (reached ?? -1) }) ?? (j < blocks.count ? j : nil) {
                        let id = blocks[after].id.uuidString
                        removedBefore.insert(id)
                        edits.append(ReviewEdit(id: "old-\(index)", anchorID: id, before: old[index], after: ""))
                    } else {
                        removedAtEnd = true
                        edits.append(ReviewEdit(id: "old-\(index)", anchorID: "", before: old[index], after: ""))
                    }
                }
                for index in came where !matched.contains(index) {
                    let id = blocks[index].id.uuidString
                    changes[id] = .added
                    edits.append(ReviewEdit(id: "new-\(index)", anchorID: id, before: "", after: new[index]))
                }
            }
        }
        let positions = Dictionary(uniqueKeysWithValues: document.blocks.enumerated().map { ($0.element.id.uuidString, $0.offset) })
        // In page order. At one block, what was removed before it comes first, as the page shows it, then the block's own.
        func place(_ edit: (offset: Int, element: ReviewEdit)) -> (Int, Int, Int) {
            (positions[edit.element.anchorID] ?? document.blocks.count, edit.element.after.isEmpty ? 0 : 1, edit.offset)
        }
        edits = edits.enumerated().sorted { place($0) < place($1) }.map(\.element)
        reviewEdits = edits
        selectedReviewEdit = min(selectedReviewEdit, max(0, edits.count - 1))
        let count = changes.count + removedBefore.count + (removedAtEnd ? 1 : 0)
        if count != changeCount { changeCount = count }
        self.changes = changes
        self.removedBefore = removedBefore
        self.removedAtEnd = removedAtEnd
        textView?.needsDisplay = true
        if showDiff { refreshDiff() }
        if showHistory { rebuild() }
    }

    func toggleChanges() {
        showChanges.toggle()
        compareWithHead()
    }

    /// The Markdown files a link can point at: those in the window's sidebar folders and those beside this one.
    func linkTargets() -> [URL] {
        var files = workspaceFolders.flatMap(FolderTrees.markdown(in:))
        if let baseURL {
            let beside = (try? FileManager.default.contentsOfDirectory(at: baseURL, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            files += beside.filter { FilePrep.detect(filename: $0.lastPathComponent).isMarkdown }
        }
        var seen = Set<String>()
        return files.map(\.standardizedFileURL).filter { seen.insert($0.path).inserted }
    }

    /// Folders a link may reach into without the file being copied next to the document.
    func linkRoots() -> [URL] {
        workspaceFolders + (repoRoot.map { [$0] } ?? [])
    }

    func toggleDiff() {
        showDiff.toggle()
        if showDiff {
            showSpellingReview = false
            if showHistory { showHistory = false; rebuild() }
            showSource = false
            refreshDiff()
            refreshHead()
        } else {
            releaseBase()
        }
    }

    private func refreshDiff() {
        let lines = LineDiff.lines(old: headText ?? "", new: sourceText)
        if lines != diff { diff = lines }
    }

    /// Underlines, in the warning color, links to files that aren't there and to headings that don't exist.
    /// The underline is the layout's, not the text's, so it's never saved or undone.
    func markLinks() {
        guard let textView, let layout = textView.layoutManager, let storage = textView.textStorage else { return }
        let all = NSRange(location: 0, length: storage.length)
        layout.removeTemporaryAttribute(.underlineColor, forCharacterRange: all)
        layout.removeTemporaryAttribute(.underlineStyle, forCharacterRange: all)
        guard kind == .markdown else { return }
        let own = LinkCheck.anchors(in: document)
        var others: [URL: Set<String>] = [:]
        let warning = theme.calloutColor(.caution)
        storage.enumerateAttribute(.link, in: all) { value, range, _ in
            guard let target = (value as? String) ?? (value as? URL)?.absoluteString else { return }
            // A workspace lookup belongs to Check Links, never to typing or redrawing a page.
            if let wiki = WikiLink(target), !wiki.page.isEmpty { return }
            guard LinkCheck.problem(with: target, base: baseURL, own: own, others: &others) != nil else { return }
            layout.addTemporaryAttributes([.underlineColor: warning, .underlineStyle: NSUnderlineStyle.thick.rawValue | NSUnderlineStyle.patternDot.rawValue], forCharacterRange: range)
        }
    }

    /// Follow local notes off the main thread. Only the separate web button contacts servers.
    func checkLinks() {
        guard kind == .markdown, !showLinkReport else { return }
        let scope = WikiScope(self), original = document, current = fileURL
        linkReport = LinkReport(checkingFiles: true)
        showLinkReport = true
        let scan = Task.detached(priority: .userInitiated) {
            LinkReport.scan(original, current: current, scope: scope)
        }
        linkScan = scan
        Task { [weak self] in
            let report = await scan.value
            guard let self, self.linkScan == scan else { return }
            self.linkScan = nil
            guard self.fileURL == current, self.document == original else {
                self.showLinkReport = false
                return
            }
            self.linkReport = report
        }
    }

    func checkWebLinks() {
        guard showLinkReport, !linkReport.checkingWeb else { return }
        var report = linkReport
        report.checkingWeb = true
        linkReport = report
        Task {
            let web = await LinkCheck.checkWeb(report.webLinks)
            guard self.linkReport.id == report.id else { return }
            report.issues += web
            report.issues.sort { ($0.link.source?.path ?? "", $0.link.block) < ($1.link.source?.path ?? "", $1.link.block) }
            report.checkingWeb = false
            report.checkedWeb = true
            self.linkReport = report
        }
    }

    /// Keep the results visible through dismissal and open the tab only once the sheet is gone.
    func linkReportClosed() {
        linkScan?.cancel()
        linkScan = nil
        linkReport = LinkReport()
        guard let link = linkToOpen, let source = link.source else { return }
        linkToOpen = nil
        openFile?(source, link.line > 0 ? .line(link.line) : nil, true)
    }

    /// Selects a link from the report on the page. One inside a table or callout isn't in the page's own text,
    /// so its block is shown instead.
    func reveal(_ link: DocumentLink) {
        if link.source != nil {
            linkToOpen = link
            showLinkReport = false
            return
        }
        guard let textView, let storage = textView.textStorage else { return }
        var found: NSRange?
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard ((value as? String) ?? (value as? URL)?.absoluteString) == link.target else { return }
            found = range
            stop.pointee = true
        }
        if found == nil, document.blocks.indices.contains(link.block) {
            let id = document.blocks[link.block].id.uuidString
            found = shown.order.first { $0.id == id }?.range
        }
        guard let found else { return }
        textView.scrollRangeToVisible(found)
        flash(found)
    }
}

private enum ReviewWords {
    private static let pattern = try! NSRegularExpression(pattern: "[\\p{L}\\p{N}_]+|\\s+|[^\\p{L}\\p{N}_\\s]+")

    static func plain(_ markdown: String) -> String {
        MDDocument.parse(markdown).blocks.map(\.plainText).joined(separator: "\n")
    }

    private static func tokens(_ text: String) -> [(String, NSRange)] {
        let ns = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { (ns.substring(with: $0.range), $0.range) }
    }

    static func summary(before: String, after: String) -> (String, String) {
        let old = tokens(plain(before)).map(\.0)
        let new = tokens(plain(after)).map(\.0)
        let difference = new.difference(from: old)
        var removed = Set<Int>(), added = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        return (old.indices.filter { removed.contains($0) }.map { old[$0] }.joined().trimmingCharacters(in: .whitespacesAndNewlines),
                new.indices.filter { added.contains($0) }.map { new[$0] }.joined().trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func mark(_ text: String, attributes: [NSAttributedString.Key: Any], color: NSColor, key: NSAttributedString.Key) -> NSAttributedString {
        var attrs = attributes
        attrs[key] = true
        attrs[.foregroundColor] = color
        attrs[.backgroundColor] = color.withAlphaComponent(0.15)
        if key == ReviewKey.removed { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return NSAttributedString(string: text, attributes: attrs)
    }

    /// The words `markdown` reads as, compared with what the page shows: a list's items one to a line, the ones inside
    /// other items too, as the page lays them out.
    static func compared(_ markdown: String) -> String {
        func items(_ list: [MDListItem]) -> [String] {
            list.flatMap { item in
                [item.inlines.plain] + item.children.flatMap { child -> [String] in
                    if case .list(_, _, _, let nested) = child { return items(nested) } else { return [] }
                }
            }
        }
        let blocks = MDDocument.parse(markdown).blocks
        if blocks.count == 1, case .list(_, _, _, let list) = blocks[0] { return items(list).joined(separator: "\n") }
        return plain(markdown)
    }

    /// `current`'s words with what changed since `before`, and which of them are words: a list's bullets and numbers
    /// (`HBKey.marker`) aren't, and are kept as they are, out of the comparison.
    private static func compare(before: String, current: NSAttributedString) -> (old: [(String, NSRange)], all: [(String, NSRange)], words: [Int], removed: Set<Int>, added: Set<Int>) {
        let old = tokens(before)
        let all = tokens(current.string)
        let words = all.indices.filter { current.attribute(HBKey.marker, at: all[$0].1.location, effectiveRange: nil) == nil }
        var removed = Set<Int>(), added = Set<Int>()
        for change in words.map({ all[$0].0 }).difference(from: old.map(\.0)) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        return (old, all, words, removed, added)
    }

    static func diff(before: String, current: NSAttributedString, theme: HBTheme) -> NSAttributedString {
        let (old, all, words, removed, added) = compare(before: before, current: current)
        let result = NSMutableAttributedString()
        let fallback = words.first.map { current.attributes(at: all[$0].1.location, effectiveRange: nil) } ?? [:]
        var i = 0, j = 0
        func flushRemoved() {
            var text = ""
            while i < old.count, removed.contains(i) { text += old[i].0; i += 1 }
            if !text.isEmpty { result.append(mark(text, attributes: fallback, color: theme.calloutColor(.caution), key: ReviewKey.removed)) }
        }
        for (k, token) in all.enumerated() {
            let piece = current.attributedSubstring(from: token.1)
            guard j < words.count, words[j] == k else { result.append(piece); continue }
            flushRemoved()
            if added.contains(j) {
                let marked = NSMutableAttributedString(attributedString: piece)
                marked.addAttributes([ReviewKey.added: true, .foregroundColor: theme.calloutColor(.tip),
                                      .backgroundColor: theme.calloutColor(.tip).withAlphaComponent(0.25)],
                                     range: NSRange(location: 0, length: marked.length))
                result.append(marked)
            } else {
                result.append(piece)
                i += 1
            }
            j += 1
        }
        flushRemoved()
        return result
    }

    /// Where `current` first differs from `before`, in `current`: the first words added (not a line break or a space
    /// alone), or else the word that took the place of the first ones removed.
    static func firstChange(before: String, current: NSAttributedString) -> NSRange? {
        let (old, all, words, removed, added) = compare(before: before, current: current)
        var i = 0
        for j in words.indices {
            let blank = all[words[j]].0.allSatisfy(\.isWhitespace)
            if added.contains(j), !blank {
                var end = j
                while end + 1 < words.count, added.contains(end + 1), !all[words[end + 1]].0.contains(where: \.isNewline) { end += 1 }
                return NSRange(location: all[words[j]].1.location, length: NSMaxRange(all[words[end]].1) - all[words[j]].1.location)
            }
            if removed.contains(i), !added.contains(j) {
                return all[(words[j...].first { !all[$0].0.allSatisfy(\.isWhitespace) } ?? words[j])].1
            }
            while i < old.count, removed.contains(i) { i += 1 }
            if !added.contains(j) { i += 1 }
        }
        return removed.isEmpty ? nil : words.last.map { all[$0].1 }
    }

    /// The cells of a table that differ from the table it was, as [row, column] with the header as row 0: a row that's
    /// new whole, a row in an old one's place cell by cell.
    static func changedCells(old: (header: [MDCell], rows: [[MDCell]]), new: (header: [MDCell], rows: [[MDCell]])) -> Set<[Int]> {
        var cells = Set<[Int]>()
        func compare(_ was: [MDCell], _ now: [MDCell], row: Int) {
            for column in now.indices where !was.indices.contains(column) || was[column].inlines != now[column].inlines { cells.insert([row, column]) }
        }
        compare(old.header, new.header, row: 0)
        let (was, now) = (old.rows.map { $0.map(\.inlines) }, new.rows.map { $0.map(\.inlines) })
        var removed = Set<Int>(), added = Set<Int>()
        for change in now.difference(from: was) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        var i = 0, j = 0
        while j < now.count {
            guard removed.contains(i) || added.contains(j) else { i += 1; j += 1; continue }
            var gone: [Int] = [], came: [Int] = []
            while removed.contains(i) { gone.append(i); i += 1 }
            while added.contains(j) { came.append(j); j += 1 }
            // An edited row is the old one alike in the most cells, the first above all (it usually names the row); the
            // rest came new and are marked whole. Paired in order, a row put in above an edited one took its place.
            let pairs = LineDiff.strongestPairs(gone, came) { g, c in
                let same = zip(was[g], now[c]).filter { $0 == $1 }.count
                return same == 0 ? 0 : same * 2 + (was[g].first == now[c].first ? 1 : 0)
            }
            let from = Dictionary(uniqueKeysWithValues: pairs.map { ($1, $0) })
            for row in came {
                if let earlier = from[row] { compare(old.rows[earlier], new.rows[row], row: row + 1) } else { new.rows[row].indices.forEach { cells.insert([row + 1, $0]) } }
            }
        }
        return cells
    }
}

/// The page against the last commit, or the version picked in its history, line by line: what's gone in red,
/// what's new in green.
@MainActor
struct DiffPane: NSViewRepresentable {
    var lines: [DiffLine]
    var theme: HBTheme
    /// What it compares with (`PageController.comparisonTitle`), which VoiceOver reads as its name.
    var title: String

    func makeNSView(context: Context) -> NSScrollView {
        let view = NSTextView()
        view.isEditable = false
        // Copied as words: rich text would take the theme's colours along.
        view.isRichText = false
        view.textContainerInset = NSSize(width: 8, height: 12)
        view.autoresizingMask = [.width]
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        view.setAccessibilityLabel(title)
        view.backgroundColor = theme.codeBackground
        let text = Self.text(lines, theme: theme)
        if view.attributedString() != text { view.textStorage?.setAttributedString(text) }
    }

    static func text(_ lines: [DiffLine], theme: HBTheme) -> NSAttributedString {
        let font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        let text = NSMutableAttributedString()
        if lines.isEmpty {
            text.append(NSAttributedString(string: "No changes since the last commit.", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: theme.muted]))
        }
        for line in lines {
            let (mark, tint): (String, NSColor?) = switch line.kind {
            case .added: ("+ ", theme.calloutColor(.tip))
            case .removed: ("− ", theme.calloutColor(.caution))
            case .gap: ("  ⋯", nil)
            case .same: ("  ", nil)
            }
            // A wrapped line goes on under its text, not its mark.
            let style = NSMutableParagraphStyle()
            style.headIndent = (mark as NSString).size(withAttributes: [.font: font]).width
            if let tint {
                // The row's colour runs the pane's width, as a block, not only behind the words (ragged edges).
                let row = NSTextBlock()
                row.backgroundColor = tint.withAlphaComponent(0.14)
                row.setContentWidth(100, type: .percentageValueType)
                style.textBlocks = [row]
            }
            let piece = NSMutableAttributedString(string: mark + line.text + "\n", attributes: [
                .font: font, .foregroundColor: line.kind == .same ? theme.codeInk : (tint ?? theme.muted), .paragraphStyle: style])
            // Beside the line it became or came from, what changed in it, word by word.
            if let tint, let partner = line.partner {
                let start = (mark as NSString).length
                for range in LineDiff.changedWords(in: line.text, against: partner) {
                    piece.addAttribute(.backgroundColor, value: tint.withAlphaComponent(0.4), range: NSRange(location: start + range.location, length: range.length))
                }
            }
            text.append(piece)
        }
        return text
    }
}
