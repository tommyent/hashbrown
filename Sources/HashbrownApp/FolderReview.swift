import AppKit
import SwiftUI

/// One queue for a window's tabs. Reviewing a report never moves its local history baseline.
@MainActor
final class FolderReview: ObservableObject, Equatable {
    nonisolated static func == (lhs: FolderReview, rhs: FolderReview) -> Bool { lhs === rhs }

    let folder: URL
    private let key: String
    private var hidden: Set<URL>
    private var watcher: FolderWatcher?
    private var blocked = false
    private var scanning = false
    private var rescan = false
    private var positions: [URL: Int] = [:]
    @Published private(set) var loaded = false
    @Published private(set) var files: [URL] = []
    @Published private(set) var reviewed: Set<URL> = []
    @Published private(set) var marking = false
    @Published var message: String?

    init(_ folder: URL, hidden: Set<URL>) {
        self.folder = URL(fileURLWithPath: FolderScan.real(folder), isDirectory: true)
        self.hidden = hidden
        key = "reviewedFolder." + PageMemory.digest(self.folder.path)
        watch()
    }

    func updateHidden(_ folders: Set<URL>) {
        guard hidden != folders else { return }
        hidden = folders
        watch()
    }

    private func watch() {
        blocked = hidden.contains { folder.path == $0.path || folder.isInside($0) }
        if blocked {
            watcher = nil
            files = []
            positions = [:]
            reviewed = []
            loaded = true
            return
        }
        watcher = FolderWatcher(folder, ignoring: hidden.map(\.path)) { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    // Only files explicitly reviewed need a date lookup. No note text goes into the record.
    private var dates: [String: Double] {
        UserDefaults.hashbrown.dictionary(forKey: key) as? [String: Double] ?? [:]
    }

    nonisolated private static func stamp(_ file: URL) -> Double? {
        let values = try? URL(fileURLWithPath: file.path).resourceValues(forKeys: [.contentModificationDateKey])
        return values?.contentModificationDate?.timeIntervalSince1970
    }

    func refresh() {
        guard !blocked else { return }
        guard !scanning else { rescan = true; return }
        scanning = true
        let folder = folder, hidden = hidden, dates = dates
        Task { [weak self] in
            let (files, marked) = await Task.detached(priority: .utility) {
                let files = FolderScan.scan(folder, hidden: hidden).files
                let marked = files.filter { file in
                    guard let date = dates[file.path] else { return false }
                    return Self.stamp(file) == date
                }
                return (files, Set(marked))
            }.value
            guard let self else { return }
            self.scanning = false
            if self.rescan {
                self.rescan = false
                self.refresh()
                return
            }
            guard hidden == self.hidden else { return }
            self.positions = Dictionary(files.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            self.files = files
            self.reviewed = marked
            self.loaded = true
        }
    }

    /// FolderScan uses realpath. Foundation can shorten /private/tmp to /tmp for the very same file.
    func listed(_ current: URL?) -> URL? {
        guard let current else { return nil }
        if positions[current] != nil { return current }
        let file = URL(fileURLWithPath: FolderScan.real(current), isDirectory: false)
        return positions[file] == nil ? nil : file
    }

    func adjacent(to file: URL?, by step: Int) -> URL? {
        guard let file = listed(file), let index = positions[file] else {
            return step > 0 ? (files.first { !reviewed.contains($0) } ?? files.first) : nil
        }
        let next = index + step
        return files.indices.contains(next) ? files[next] : nil
    }

    func toggle(_ file: URL, text: String) async {
        guard !marking, let file = listed(file) else { return }
        message = nil
        if reviewed.contains(file) {
            record(file, stamp: nil)
            return
        }
        marking = true
        defer { marking = false }
        // A watcher may not have delivered an outside save yet. Only mark the text the person saw.
        let stamp = await Task.detached(priority: .userInitiated) { () -> Double? in
            guard let date = Self.stamp(file), let bytes = try? Data(contentsOf: file),
                  FilePrep.decode(bytes).utf8.elementsEqual(text.utf8), Self.stamp(file) == date else { return nil }
            return date
        }.value
        guard let stamp, positions[file] != nil else {
            message = "This page differs from the file on disk. Save or reload it before marking it reviewed."
            refresh()
            return
        }
        record(file, stamp: stamp)
    }

    private func record(_ file: URL, stamp: Double?) {
        var saved = dates
        saved[file.path] = stamp
        UserDefaults.hashbrown.set(saved, forKey: key)
        if stamp == nil { reviewed.remove(file) } else { reviewed.insert(file) }
        if scanning { rescan = true }
    }
}

/// A loose note gets a temporary queue without changing any saved workspace.
struct FolderReviewFiles: View {
    @ObservedObject var review: FolderReview
    let page: PageController
    let current: URL?

    var body: some View {
        let selected = review.listed(current)
        VStack(alignment: .leading, spacing: 4) {
            Label(review.folder.lastPathComponent, systemImage: "folder")
                .font(.headline).lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .help(review.folder.path)
            ScrollViewReader { proxy in
                List(review.files, id: \.self) { file in
                    let marked = review.reviewed.contains(file)
                    Button {
                        if selected != file { page.openFile?(file, nil, false) }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: marked ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(marked ? Color(nsColor: page.theme.accent) : Color.secondary)
                            Text(String(file.path.dropFirst(review.folder.path.count + 1)))
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(RoundedRectangle(cornerRadius: 6)
                        .fill(Color(nsColor: page.theme.primary).opacity(selected == file ? 0.2 : 0)))
                    .help(file.path)
                    .id(file)
                }
                .listStyle(.sidebar)
                .onChange(of: selected, initial: true) { _, url in
                    if let url { proxy.scrollTo(url) }
                }
            }
        }
    }
}

extension PageController {
    // A keyboard shortcut may outlive the view that installed it. Resolve each key against the live page.
    func stepInFolderReview(_ step: Int) {
        guard let target = folderReview?.adjacent(to: fileURL, by: step) else { return }
        openFile?(target, nil, false)
    }

    func toggleFolderReviewMark() {
        guard let review = folderReview, let file = review.listed(fileURL) else { return }
        let text = sourceText
        Task { await review.toggle(file, text: text) }
    }
}

struct FolderReviewStrip: View {
    @ObservedObject var review: FolderReview
    @ObservedObject var page: PageController
    let current: URL?

    var body: some View {
        let file = review.listed(current)
        let previous = review.adjacent(to: file, by: -1)
        let next = review.adjacent(to: file, by: 1)
        HStack(spacing: 10) {
            if !review.loaded {
                Text("Finding Markdown files…")
            } else if review.files.isEmpty {
                Text("No Markdown files to review")
            } else {
                ViewThatFits(in: .horizontal) {
                    Text("\(review.folder.lastPathComponent)  ·  \(review.reviewed.count) of \(review.files.count) reviewed").fixedSize()
                    Text("\(review.reviewed.count) of \(review.files.count) reviewed").fixedSize()
                    Text("\(review.reviewed.count)/\(review.files.count)").fixedSize()
                }
                .monospacedDigit()
                .layoutPriority(-1)
                .help(review.folder.path)
                if let file {
                    let marked = review.reviewed.contains(file)
                    Button(action: page.toggleFolderReviewMark) {
                        Label(marked ? "Reviewed" : "Mark Reviewed", systemImage: marked ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(marked ? Color(nsColor: page.theme.accent) : Color.primary)
                    }
                    .fixedSize()
                    .keyboardShortcut(.return, modifiers: [.command, .control])
                    .disabled(review.marking || review.listed(page.fileURL) != file)
                    .help(marked ? "Mark this file unreviewed (⌃⌘Return)" : "Mark the saved file reviewed (⌃⌘Return)")
                } else if next != nil {
                    Button(review.reviewed.isEmpty ? "Start Review" : "Resume Review") { page.stepInFolderReview(1) }
                }
            }
            Spacer(minLength: 0)
            Button { page.stepInFolderReview(-1) } label: {
                Label("Previous File", systemImage: "chevron.left").labelStyle(.iconOnly)
            }
            .keyboardShortcut("[", modifiers: [.option, .command])
            .help("Previous file (⌥⌘[)")
            .disabled(previous == nil)
            Button { page.stepInFolderReview(1) } label: {
                Label("Next File", systemImage: "chevron.right").labelStyle(.iconOnly)
            }
            .keyboardShortcut("]", modifiers: [.option, .command])
            .help("Next file (⌥⌘])")
            .disabled(next == nil)
            Button { page.folderReview = nil } label: {
                Label("End Folder Review", systemImage: "xmark").labelStyle(.iconOnly)
            }
            .help("End folder review and keep the marks")
        }
        .alert("Couldn’t mark this file", isPresented: Binding(
            get: { review.message != nil }, set: { if !$0 { review.message = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: { Text(review.message ?? "") }
        .buttonStyle(.plain)
        .font(.callout)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background { Color(nsColor: page.theme.accent).opacity(0.09) }
    }
}
