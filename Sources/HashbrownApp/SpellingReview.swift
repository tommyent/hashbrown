import AppKit
import SwiftUI

extension PageController {
    var canReviewSpelling: Bool { canToggleEditing && (kind == .markdown || kind == .plain) }

    func toggleSpellingReview() {
        guard canReviewSpelling else { return }
        if showSpellingReview { showSpellingReview = false; return }
        if showSource { toggleSource() }
        if showDiff { toggleDiff() }
        setEditing(true)
        showChat = false
        showSpellingReview = true
    }
}

@MainActor
final class SpellingReview: ObservableObject {
    let page: PageController
    private var edits: NotificationToken?
    private var scannedText = ""

    init(page: PageController) {
        self.page = page
        guard let storage = page.textView?.textStorage else { return }
        edits = NotificationToken(NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.dismissed.isEmpty, let storage = self.page.textView?.textStorage,
                      storage.editedMask.contains(.editedCharacters) else { return }
                if storage.changeInLength == 0 && storage.string == self.scannedText { return }
                // The notification gives the new range. Only occurrences outside the old edit survive.
                let changed = storage.editedRange
                let delta = storage.changeInLength
                self.dismissed = Set(self.dismissed.compactMap { hit in
                    if NSMaxRange(hit.range) <= changed.location { return hit }
                    guard hit.range.location >= NSMaxRange(changed) - delta else { return nil }
                    var shifted = hit
                    shifted.range.location += delta
                    return shifted
                })
            }
        })
    }

    struct Hit: Hashable {
        var range: NSRange
        let word: String
    }

    @Published var hits: [Hit] = []
    var dismissed: Set<Hit> = []
    @Published var selected: Hit?
    @Published var checking = true
    @Published var retry = 0
    @Published var unavailable = false

    static func check(_ text: String, tag: Int) async -> [NSRange] {
        await withCheckedContinuation { continuation in
            _ = NSSpellChecker.shared.requestChecking(
                of: text, range: NSRange(location: 0, length: text.utf16.count),
                types: HBTextView.spellingOnlyCheckingTypes, options: [:],
                inSpellDocumentWithTag: tag
            ) { _, results, _, _ in
                continuation.resume(returning: results.filter { $0.resultType == .spelling }.map(\.range))
            }
        }
    }

    private var corrected: (at: Int, text: String)?

    func scan(using request: (String, Int) async -> [NSRange] = SpellingReview.check) async {
        checking = hits.isEmpty
        unavailable = false
        do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        guard let view = page.textView, let storage = view.textStorage else {
            checking = false
            unavailable = true
            return
        }
        let text = storage.string
        let prose = view.readText(in: NSRange(location: 0, length: storage.length))
        let body = prose.text as NSString
        var found: [Hit] = []
        var start = 0
        while start < body.length {
            guard !Task.isCancelled else { return }
            var end = min(start + 16_000, body.length)
            if end < body.length {
                let boundary = body.rangeOfCharacter(from: .whitespacesAndNewlines, options: .backwards,
                                                    range: NSRange(location: start, length: end - start))
                if boundary.location == NSNotFound {
                    // Skip a single oversized token rather than reporting fragments of it.
                    let next = body.rangeOfCharacter(from: .whitespacesAndNewlines, range: NSRange(location: end, length: body.length - end))
                    start = next.location == NSNotFound ? body.length : NSMaxRange(next)
                    continue
                }
                end = NSMaxRange(boundary)
            }
            let chunk = body.substring(with: NSRange(location: start, length: end - start))
            let ranges = await checkedRanges(chunk, tag: view.spellCheckerDocumentTag, using: request)
            guard !Task.isCancelled, view.string == text else { return }
            guard let ranges else {
                checking = false
                unavailable = true
                return
            }
            for range in ranges {
                let mapped = prose.onPage(NSRange(location: start + range.location, length: range.length))
                guard mapped.length == range.length, NSMaxRange(mapped) <= storage.length,
                      !view.shouldSkipSpelling(in: mapped) else { continue }
                let hit = Hit(range: mapped, word: (text as NSString).substring(with: mapped))
                if !dismissed.contains(hit) { found.append(hit) }
            }
            start = end
        }
        guard !Task.isCancelled, view.string == text else { return }
        scannedText = text
        checking = false
        hits = found
        if let corrected, corrected.text == text, !hits.isEmpty {
            reveal(hits[min(corrected.at, hits.count - 1)])
        } else if let selected, !hits.contains(selected) {
            self.selected = nil
        }
        corrected = nil
    }

    /// A slow empty reply can mean the service timed out even after a successful check.
    private func checkedRanges(_ text: String, tag: Int, using request: (String, Int) async -> [NSRange]) async -> [NSRange]? {
        let service = SpellService.shared
        for attempt in 0...2 {
            guard !Task.isCancelled else { return nil }
            let began = CFAbsoluteTimeGetCurrent()
            let ranges = await request(text, tag)
            let slow = CFAbsoluteTimeGetCurrent() - began >= SpellService.slowReplyThreshold
            if slow { service.noteSlowOrColdResponse() }
            if !ranges.isEmpty { service.markReady(); return ranges }
            if (!slow && service.isReady) || !text.contains(where: \.isLetter) { return [] }
            guard !Task.isCancelled, attempt < 2 else { break }
            let ready = await withCheckedContinuation { waiter in
                service.confirmResponsive { waiter.resume(returning: $0) }
            }
            if ready { service.markReady() }
        }
        service.ensureReady()
        return nil
    }

    @discardableResult func reveal(_ hit: Hit) -> HBTextView? {
        guard !checking, page.allowEdit(), let view = page.textView, let storage = view.textStorage,
              storage.string == scannedText, hits.contains(hit),
              NSMaxRange(hit.range) <= storage.length,
              (storage.string as NSString).substring(with: hit.range) == hit.word,
              !view.shouldSkipSpelling(in: hit.range) else { return nil }
        selected = hit
        view.window?.makeFirstResponder(view)
        view.setSelectedRange(hit.range)
        view.scrollRangeToVisible(hit.range)
        return view
    }

    func dismiss(_ hit: Hit) {
        guard page.textView?.string == scannedText, let i = hits.firstIndex(of: hit) else { return }
        dismissed.insert(hit)
        hits.remove(at: i)
        if !hits.isEmpty { reveal(hits[min(i, hits.count - 1)]) }
    }

    func accept(_ correction: String, for hit: Hit) {
        guard let index = hits.firstIndex(of: hit), let view = reveal(hit), let storage = view.textStorage,
              view.shouldChangeText(in: hit.range, replacementString: correction) else { return }
        view.breakUndoCoalescing()
        storage.replaceCharacters(in: hit.range, with: correction)
        view.didChangeText()
        corrected = (index, storage.string)
        view.undoManager?.setActionName("Correct Spelling")
    }
}

struct SpellingReviewPanel: View {
    @ObservedObject var page: PageController
    @StateObject private var review: SpellingReview

    init(page: PageController) {
        self.page = page
        _review = StateObject(wrappedValue: SpellingReview(page: page))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Spelling").font(.title3.bold())
                if !review.checking && !review.hits.isEmpty {
                    Text(review.hits.count.formatted()).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                Button { page.showSpellingReview = false } label: {
                    Label("Close Spelling", systemImage: "xmark").labelStyle(.iconOnly)
                }.buttonStyle(.plain)
            }
            if review.checking {
                ProgressView("Checking spelling…").controlSize(.small)
            } else if review.unavailable {
                Text("Spelling is unavailable.").foregroundStyle(.secondary)
                Button("Try Again") { review.retry += 1 }
            } else if review.hits.isEmpty {
                Label(review.dismissed.isEmpty ? "No spelling issues found" : "Review complete", systemImage: "checkmark.circle")
                if !review.dismissed.isEmpty {
                    Button("Review Dismissed Words") { review.dismissed = []; review.retry += 1 }
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(review.hits, id: \.self) { hit in
                                Suggestion(word: hit.word, tag: page.textView?.spellCheckerDocumentTag ?? 0,
                                           select: { review.reveal(hit) }, accept: { review.accept($0, for: hit) }, dismiss: { review.dismiss(hit) })
                                    .padding(12)
                                    .background(Color(nsColor: page.theme.primary).opacity(review.selected == hit ? 0.14 : 0.05),
                                                in: RoundedRectangle(cornerRadius: 9))
                            }
                        }
                    }
                    .onChange(of: review.selected) { _, hit in if let hit { proxy.scrollTo(hit) } }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(16)
        .task(id: page.sourceText) { await review.scan() }
        .id(review.retry)
        .onReceive(NotificationCenter.default.publisher(for: SpellService.didBecomeReady)) { _ in
            if review.unavailable { review.retry += 1 }
        }
    }

    private struct Suggestion: View {
        let word: String
        let tag: Int
        let select: () -> Void
        let accept: (String) -> Void
        let dismiss: () -> Void
        @State private var guesses: [String] = []

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                Button(action: select) {
                    Text(word).font(.headline).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).help("Show on page")
                HStack {
                    if let first = guesses.first {
                        Button(first) { accept(first) }.buttonStyle(.borderedProminent).lineLimit(1)
                            .help("Replace \(word) with \(first)")
                        if guesses.count > 1 {
                            Menu {
                                ForEach(guesses.dropFirst(), id: \.self) { guess in
                                    Button(guess) { accept(guess) }
                                }
                            } label: {
                                Label("More suggestions", systemImage: "chevron.down").labelStyle(.iconOnly)
                            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        }
                    } else {
                        Text("No suggestion").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("Dismiss", action: dismiss).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            .task {
                guesses = NSSpellChecker.shared.guesses(forWordRange: NSRange(location: 0, length: word.utf16.count),
                                                        in: word, language: nil, inSpellDocumentWithTag: tag) ?? []
            }
        }
    }
}
