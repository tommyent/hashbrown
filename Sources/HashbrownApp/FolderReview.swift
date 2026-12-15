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
        self.folder = folder.resolvingSymlinksInPath()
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

    func contains(_ file: URL) -> Bool { positions[file] != nil }

    func adjacent(to file: URL?, by step: Int) -> URL? {
        guard let file, let index = positions[file] else {
            return step > 0 ? (files.first { !reviewed.contains($0) } ?? files.first) : nil
        }
        let next = index + step
        return files.indices.contains(next) ? files[next] : nil
    }

    func toggle(_ file: URL, text: String) async {
        guard !marking, contains(file) else { return }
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
        guard let stamp, contains(file) else {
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

struct FolderReviewStrip: View {
    @ObservedObject var review: FolderReview
    @ObservedObject var page: PageController
    let current: URL?

    var body: some View {
        let file = current?.resolvingSymlinksInPath()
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
                .help(review.folder.path)
                if let file, review.contains(file) {
                    let marked = review.reviewed.contains(file)
                    Button {
                        let text = page.sourceText
                        Task { await review.toggle(file, text: text) }
                    } label: {
                        Label(marked ? "Reviewed" : "Mark Reviewed", systemImage: marked ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(marked ? Color(nsColor: page.theme.accent) : Color.primary)
                    }
                    .keyboardShortcut(.return, modifiers: [.command, .control])
                    .disabled(review.marking || page.fileURL != current)
                    .help(marked ? "Mark this file unreviewed (⌃⌘Return)" : "Mark the saved file reviewed (⌃⌘Return)")
                } else if let next {
                    Button(review.reviewed.isEmpty ? "Start Review" : "Resume Review") { page.openFile?(next, nil, false) }
                }
            }
            Spacer(minLength: 0)
            Button { if let previous { page.openFile?(previous, nil, false) } } label: {
                Label("Previous File", systemImage: "chevron.left").labelStyle(.iconOnly)
            }
            .keyboardShortcut("[", modifiers: [.option, .command])
            .help("Previous file (⌥⌘[)")
            .disabled(previous == nil)
            Button { if let next { page.openFile?(next, nil, false) } } label: {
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
