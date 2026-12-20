import AppKit
import SwiftUI

/// Edit → Spelling and Grammar submenu wired to the active page's editable text view (or active table/callout field).
struct SpellingMenu: View {
    var page: PageController?
    /// Passed as a value so SwiftUI re-renders `.disabled` as soon as `page.editing` or `page.kind` changes
    /// without waiting for a window focus change.
    var canSpellCheck: Bool
    @ObservedObject private var app = AppState.shared

    enum Item: Equatable {
        case showPanel
        case checkDocument
        case whileTyping
    }

    static let title = "Spelling and Grammar"
    static let items: [(id: Item, title: String, key: String?)] = [
        (.showPanel, "Show Spelling and Grammar", "⌘:"),
        (.checkDocument, "Check Document Now", "⌘;"),
        (.whileTyping, "Check Spelling While Typing", nil)
    ]

    var body: some View {
        Menu(Self.title) {
            Group {
                Button("Show Spelling and Grammar") { page?.showSpellingPanel() }
                    .keyboardShortcut(":", modifiers: .command)
                Button("Check Document Now") { page?.checkNextSpelling() }
                    .keyboardShortcut(";", modifiers: .command)
                Divider()
                Toggle("Check Spelling While Typing", isOn: $app.checkSpellingWhileTyping)
            }
            .disabled(!canSpellCheck)
        }
    }
}

extension PageController {
    /// Whether this page supports spell checking right now: prose files (Markdown or plain text) while editing.
    var canSpellCheck: Bool {
        editing && (kind == .markdown || kind == .plain)
    }

    /// Whether continuous spell checking (red underlines while typing) should be active on this page.
    var continuousSpellCheckingWanted: Bool {
        canSpellCheck && AppState.shared.checkSpellingWhileTyping
    }

    /// The editable text view that Edit → Spelling and Grammar commands target: the active table cell or
    /// callout editor when focused, otherwise the page itself.
    var spellingTarget: NSTextView? {
        guard canSpellCheck, let textView else { return nil }
        if let editor = textView.window?.firstResponder as? TableFieldEditor,
           editor.isEditable, editor.isDescendant(of: textView) {
            return editor
        }
        return textView
    }

    /// Applies the current `checkSpellingWhileTyping` setting to the page and any active table/callout editor.
    func syncSpellChecking() {
        textView?.setSpellChecking(continuousSpellCheckingWanted)
        if let textView,
           let editor = textView.window?.firstResponder as? TableFieldEditor,
           editor.isDescendant(of: textView) {
            editor.setSpellChecking(editor.isEditable && AppState.shared.checkSpellingWhileTyping)
        }
    }

    /// Opens macOS's Spelling and Grammar panel (`⌘:`) targeted at the active page, table cell, or callout.
    func showSpellingPanel() {
        guard let target = spellingTarget else { return }
        if target === textView, textView?.window?.firstResponder !== textView {
            textView?.window?.makeFirstResponder(textView)
        }
        target.showGuessPanel(nil)
    }

    /// Jumps to the next misspelled prose word (`⌘;`), skipping code, math, link targets, and inline tags.
    func checkNextSpelling() {
        guard let target = spellingTarget else { return }
        if target === textView, textView?.window?.firstResponder !== textView {
            textView?.window?.makeFirstResponder(textView)
        }
        target.checkSpelling(nil)
    }
}

/// Helpers for filtering AppKit's right-click spelling suggestions when the pointer is over a range
/// that Hashbrown leaves unchecked (code, math, link targets, inline HTML tags, or reading mode).
enum SpellMenu {
    // Private AppKit context-menu selectors prepended for spelling suggestions and proofreading feedback:
    // `_changeSpellingFromMenu:`, `_ignoreSpellingFromMenu:`, `_learnSpellingFromMenu:`,
    // `_unlearnSpellingFromMenu:`, `_guessSpellingFromMenu:`, `_replaceFromMenu:`,
    // `_invokeProofreadingFeedbackThumbsUp:`, and `_invokeProofreadingFeedbackThumbsDown:`.
    // If a future macOS release renames any of these selectors, stripping degrades harmlessly: right-click
    // suggestions simply appear over excluded ranges while underlines, autocorrect suppression, and ⌘:/⌘;
    // filtering remain unaffected.
    private static let actions: Set<Selector> = [
        NSSelectorFromString("_changeSpellingFromMenu:"),
        NSSelectorFromString("_ignoreSpellingFromMenu:"),
        NSSelectorFromString("_learnSpellingFromMenu:"),
        NSSelectorFromString("_unlearnSpellingFromMenu:"),
        NSSelectorFromString("_guessSpellingFromMenu:"),
        NSSelectorFromString("_replaceFromMenu:"),
        NSSelectorFromString("_invokeProofreadingFeedbackThumbsUp:"),
        NSSelectorFromString("_invokeProofreadingFeedbackThumbsDown:")
    ]

    /// Removes the spelling-suggestion section AppKit prepends to a context menu (suggestions or
    /// "No Guesses Found", proofreading feedback, Ignore/Learn Spelling, and the trailing separator).
    static func stripSuggestions(from menu: NSMenu) {
        let items = menu.items
        guard let lastSpelling = items.lastIndex(where: { item in
            item.action.map { actions.contains($0) } ?? false
        }) else { return }

        // AppKit puts the entire spelling block at the very top of the menu, optionally preceded by a
        // disabled "No Guesses Found" header item (action == nil, submenu == nil).
        let contiguousBlock = items[0...lastSpelling].allSatisfy { item in
            item.isSeparatorItem
                || (item.action.map { actions.contains($0) } ?? false)
                || (!item.isEnabled && item.action == nil && item.submenu == nil)
        }
        if contiguousBlock {
            var cut = lastSpelling
            if cut + 1 < items.count, items[cut + 1].isSeparatorItem { cut += 1 }
            for index in stride(from: cut, through: 0, by: -1) {
                menu.removeItem(at: index)
            }
        } else {
            for index in stride(from: lastSpelling, through: 0, by: -1) where items[index].action.map({ actions.contains($0) }) == true {
                menu.removeItem(at: index)
            }
        }

        // Collapse leading or back-to-back separators left behind.
        while let first = menu.items.first, first.isSeparatorItem {
            menu.removeItem(at: 0)
        }
        var index = 1
        while index < menu.items.count {
            if menu.items[index].isSeparatorItem && menu.items[index - 1].isSeparatorItem {
                menu.removeItem(at: index)
            } else {
                index += 1
            }
        }
    }
}

/// Maps offsets between a prose-only buffer and its source text (`HBTextView` storage or cell Markdown).
private struct ProsePiece {
    let buf: Int
    let source: Int
    let length: Int
}

private func mapProseOffset(_ bufOffset: Int, isEnd: Bool, in pieces: [ProsePiece]) -> Int {
    guard !pieces.isEmpty else { return 0 }
    var lo = 0
    var hi = pieces.count - 1
    var found = pieces.count - 1
    while lo <= hi {
        let mid = (lo + hi) / 2
        let piece = pieces[mid]
        let pieceEnd = piece.buf + piece.length
        if isEnd ? (bufOffset <= piece.buf) : (bufOffset < piece.buf) {
            hi = mid - 1
        } else if isEnd ? (bufOffset > pieceEnd) : (bufOffset >= pieceEnd) {
            lo = mid + 1
        } else {
            found = mid
            break
        }
    }
    let piece = pieces[found]
    return piece.source + min(max(0, bufOffset - piece.buf), piece.length)
}

private func isSpellWordSeparator(_ unit: unichar) -> Bool {
    guard let scalar = UnicodeScalar(unit) else { return false }
    return CharacterSet.whitespacesAndNewlines.contains(scalar)
}

private func wordContextStart(before position: Int, in text: NSString) -> Int {
    guard position > 0 else { return 0 }
    let floor = max(0, position - 128)
    var at = position
    while at > floor {
        if isSpellWordSeparator(text.character(at: at - 1)) {
            break
        }
        at -= 1
    }
    return at
}

private func wordContextEnd(after position: Int, in text: NSString) -> Int {
    let total = text.length
    guard position < total else { return total }
    let ceiling = min(total, position + 128)
    var at = position
    while at < ceiling {
        if isSpellWordSeparator(text.character(at: at)) {
            break
        }
        at += 1
    }
    return at
}

/// Backs up to the start of the enclosing paragraph (bounded to 512 UTF-16 units) so `NSSpellChecker.check`
/// gets full sentence orthography context even when checking a single selected word or the end of a line.
private func paragraphContextStart(before position: Int, in text: NSString) -> Int {
    guard position > 0, text.length > 0 else { return 0 }
    let clamped = min(position, text.length - 1)
    let paraStart = text.paragraphRange(for: NSRange(location: clamped, length: 0)).location
    let floor = max(paraStart, position - 512)
    return floor == paraStart ? paraStart : wordContextStart(before: floor, in: text)
}

/// Advances to the end of the enclosing paragraph (bounded to 512 UTF-16 units) for trailing orthography context.
private func paragraphContextEnd(after position: Int, in text: NSString) -> Int {
    let total = text.length
    guard position < total else { return total }
    let paraEnd = NSMaxRange(text.paragraphRange(for: NSRange(location: position, length: 0)))
    let ceiling = min(paraEnd, position + 512)
    return ceiling == paraEnd ? paraEnd : wordContextEnd(after: ceiling, in: text)
}

/// Tracks whether macOS's spell service (`AppleSpell`) has actually returned a spelling result in this
/// process. On a cold session (for example a freshly booted Mac before `AppleSpell` has started and loaded
/// its lexicons), `NSSpellChecker.requestChecking` computes orthography locally and catches an internal
/// `NSPortTimeoutException` from `NSXPCSpellServerClientContext`, returning `[.orthography("en")]` with
/// zero `.spelling` results. Treating that reply as a verified clean check would cache the visible range
/// as checked forever, so editors wait for a tiny canary (`"Please recieve this."`) to come back flagged
/// before trusting or caching any empty spelling reply.
@MainActor
final class SpellService {
    static let shared = SpellService()
    static let didBecomeReady = Notification.Name("HashbrownSpellServiceDidBecomeReady")
    static let canaryText = "Please recieve this."

    private(set) var isReady = false
    private var probing = false
    private var recovering = false
    private var probeAttempt = 0
    private var probeID = 0
    private var retryWork: DispatchWorkItem?
    private var watchdogWork: DispatchWorkItem?
    private var recoveryWork: DispatchWorkItem?
    private var recentColdActivityAt: CFAbsoluteTime?
    private var confirming = false
    private var confirmWaiters: [@MainActor (Bool) -> Void] = []
    private var confirmAttempt = 0
    private var confirmWatchdog: DispatchWorkItem?
    private let probeTag = NSSpellChecker.uniqueSpellDocumentTag()

    /// Duration after cold startup or a slow spell reply during which empty orthography-only typing
    /// replies are verified rather than trusted as clean. Zero cost on warm sessions.
    static let recentlyColdWindow: TimeInterval = 120.0
    static let slowReplyThreshold: TimeInterval = 0.25

    /// True while the service is not yet ready or was recently cold/slow (so AppKit's as-you-type
    /// XPC call may still time out while ProofReader finishes warming up secondary lexicons).
    var isRecentlyCold: Bool {
        if !isReady { return true }
        guard let recentColdActivityAt else { return false }
        return CFAbsoluteTimeGetCurrent() - recentColdActivityAt < Self.recentlyColdWindow
    }

    func noteSlowOrColdResponse() {
        recentColdActivityAt = CFAbsoluteTimeGetCurrent()
    }

    #if APP_CHECKS
    /// Test hook so AppChecks can exercise cold-service retries without touching system AppleSpell.
    var probeOverride: ((_ attempt: Int, _ completion: @escaping @Sendable ([NSTextCheckingResult]) -> Void) -> Void)?
    var retryDelaysOverride: [TimeInterval]?
    private var resetGeneration = 0
    #endif

    /// Bumped by each test reset, so a reply to a page's spell request sent before it is dropped: under a full
    /// run's load such a reply came back inside the simulated cold start and marked the service ready. 0 in the app.
    var generation: Int {
        #if APP_CHECKS
        return resetGeneration
        #else
        return 0
        #endif
    }

    private static let retryDelays: [TimeInterval] = [
        0.5, 0.75, 1.0, 1.5, 2.0, 2.5, 3.0, 4.0, 5.0, 5.0,
        5.0, 5.0, 5.0, 5.0, 5.0, 5.0, 5.0, 5.0, 5.0, 5.0
    ]

    func markReady() {
        let wasReady = isReady
        isReady = true
        probing = false
        recovering = false
        probeAttempt = 0
        retryWork?.cancel()
        retryWork = nil
        watchdogWork?.cancel()
        watchdogWork = nil
        recoveryWork?.cancel()
        recoveryWork = nil
        if !wasReady {
            NotificationCenter.default.post(name: Self.didBecomeReady, object: self)
        }
    }

    func ensureReady() {
        guard !isReady, !probing, !recovering, retryWork == nil else { return }
        runCanaryProbe()
    }

    func nudgeIfNotReady() {
        guard !isReady, !probing, !recovering, retryWork == nil else { return }
        probeAttempt = 0
        runCanaryProbe()
    }

    /// Sends one coalesced canary check to confirm `AppleSpell` is actually answering right now
    /// (used only while `isRecentlyCold` after a cold start or slow reply). If the canary succeeds
    /// after a slow or timed-out window, steps AppKit's internal `timeoutIndex` down with a quick ping
    /// before notifying waiters so subsequent paragraph checks get full XPC timeout budget.
    func confirmResponsive(_ completion: @escaping @MainActor (Bool) -> Void) {
        confirmWaiters.append(completion)
        guard !confirming else { return }
        confirming = true
        let attempt = confirmAttempt
        confirmAttempt += 1
        let started = CFAbsoluteTimeGetCurrent()

        confirmWatchdog?.cancel()
        let wd = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.confirming else { return }
                self.confirmWatchdog = nil
                self.finishConfirm(alive: false)
            }
        }
        confirmWatchdog = wd
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: wd)

        let handle: @Sendable ([NSTextCheckingResult]) -> Void = { [weak self] results in
            let flagged = results.contains { $0.resultType == .spelling }
            let elapsed = CFAbsoluteTimeGetCurrent() - started
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.confirming else { return }
                    self.confirmWatchdog?.cancel()
                    self.confirmWatchdog = nil
                    if !flagged {
                        self.noteSlowOrColdResponse()
                        self.finishConfirm(alive: false)
                        return
                    }
                    if elapsed >= Self.slowReplyThreshold {
                        self.noteSlowOrColdResponse()
                    }
                    #if APP_CHECKS
                    if self.probeOverride != nil {
                        self.confirmAttempt = 0
                        self.finishConfirm(alive: true)
                        return
                    }
                    #endif
                    // Step down AppKit's NSXPCSpellServerClientContext timeoutIndex with 2 fast pings
                    // (even when AppKit's own as-you-type checks were what bumped timeoutIndex).
                    self.stepDownTimeoutForConfirm(remaining: 2)
                }
            }
        }

        #if APP_CHECKS
        if let probeOverride {
            probeOverride(attempt, handle)
            return
        }
        #endif

        let text = Self.canaryText
        let nsLength = (text as NSString).length
        _ = NSSpellChecker.shared.requestChecking(
            of: text,
            range: NSRange(location: 0, length: nsLength),
            types: HBTextView.spellingOnlyCheckingTypes,
            options: [:],
            inSpellDocumentWithTag: probeTag
        ) { _, results, _, _ in
            handle(results)
        }
    }

    private func stepDownTimeoutForConfirm(remaining: Int) {
        guard confirming else { return }
        guard remaining > 0 else {
            confirmAttempt = 0
            finishConfirm(alive: true)
            return
        }
        if confirmWatchdog == nil {
            let guardWork = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.confirming else { return }
                    self.confirmWatchdog = nil
                    self.confirmAttempt = 0
                    self.finishConfirm(alive: true)
                }
            }
            confirmWatchdog = guardWork
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: guardWork)
        }
        let text = Self.canaryText
        let nsLength = (text as NSString).length
        _ = NSSpellChecker.shared.requestChecking(
            of: text,
            range: NSRange(location: 0, length: nsLength),
            types: HBTextView.spellingOnlyCheckingTypes,
            options: [:],
            inSpellDocumentWithTag: probeTag
        ) { [weak self] _, _, _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.stepDownTimeoutForConfirm(remaining: remaining - 1)
                }
            }
        }
    }

    private func finishConfirm(alive: Bool) {
        confirming = false
        confirmWatchdog?.cancel()
        confirmWatchdog = nil
        let waiters = confirmWaiters
        confirmWaiters.removeAll()
        for waiter in waiters { waiter(alive) }
    }

    #if APP_CHECKS
    func resetForTesting(
        delays: [TimeInterval]? = nil,
        recentlyCold: Bool = false,
        override: ((_ attempt: Int, _ completion: @escaping @Sendable ([NSTextCheckingResult]) -> Void) -> Void)? = nil
    ) {
        isReady = false
        probing = false
        recovering = false
        probeAttempt = 0
        probeID += 1
        retryWork?.cancel()
        retryWork = nil
        watchdogWork?.cancel()
        watchdogWork = nil
        recoveryWork?.cancel()
        recoveryWork = nil
        recentColdActivityAt = recentlyCold ? CFAbsoluteTimeGetCurrent() : nil
        confirming = false
        confirmWaiters.removeAll()
        confirmAttempt = 0
        confirmWatchdog?.cancel()
        confirmWatchdog = nil
        retryDelaysOverride = delays
        probeOverride = override
        resetGeneration += 1
    }

    func markWarmForTesting() {
        markReady()
        recentColdActivityAt = nil
        confirming = false
        confirmWaiters.removeAll()
        confirmAttempt = 0
        confirmWatchdog?.cancel()
        confirmWatchdog = nil
        probeOverride = nil
        retryDelaysOverride = nil
    }
    #endif

    private func runCanaryProbe() {
        guard !isReady else { return }
        probing = true
        probeID += 1
        let currentID = probeID
        let attempt = probeAttempt
        let started = CFAbsoluteTimeGetCurrent()

        watchdogWork?.cancel()
        let watchdog = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isReady, self.probeID == currentID else { return }
                self.watchdogWork = nil
                self.probing = false
                self.noteSlowOrColdResponse()
                self.scheduleNextProbe()
            }
        }
        watchdogWork = watchdog
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: watchdog)

        let handle: @Sendable ([NSTextCheckingResult]) -> Void = { [weak self] results in
            let flagged = results.contains { $0.resultType == .spelling }
            let elapsed = CFAbsoluteTimeGetCurrent() - started
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if flagged {
                        self.watchdogWork?.cancel()
                        self.watchdogWork = nil
                        self.probing = false
                        let priorFailures = self.probeAttempt
                        if priorFailures > 0 || elapsed >= Self.slowReplyThreshold {
                            self.noteSlowOrColdResponse()
                        }
                        var usingOverride = false
                        #if APP_CHECKS
                        usingOverride = self.probeOverride != nil
                        #endif
                        if priorFailures > 0 && !usingOverride {
                            // Each cold timeout increments AppKit's internal NSXPCSpellServerClientContext
                            // timeoutIndex (halving its XPC wait every two timeouts). A few quick canary
                            // pings (<2 ms each once warm) step timeoutIndex back down before full-page checks.
                            self.recoverTimeoutBudget(remaining: min(priorFailures, 6))
                        } else {
                            self.markReady()
                        }
                        return
                    }
                    guard !self.isReady, !self.recovering, self.probeID == currentID else { return }
                    self.watchdogWork?.cancel()
                    self.watchdogWork = nil
                    self.probing = false
                    self.noteSlowOrColdResponse()
                    self.scheduleNextProbe()
                }
            }
        }

        #if APP_CHECKS
        if let probeOverride {
            probeOverride(attempt, handle)
            return
        }
        #endif

        let text = Self.canaryText
        let nsLength = (text as NSString).length
        _ = NSSpellChecker.shared.requestChecking(
            of: text,
            range: NSRange(location: 0, length: nsLength),
            types: HBTextView.spellingOnlyCheckingTypes,
            options: [:],
            inSpellDocumentWithTag: probeTag
        ) { _, results, _, _ in
            handle(results)
        }
    }

    private func recoverTimeoutBudget(remaining: Int) {
        guard !isReady else { return }
        guard remaining > 0 else {
            markReady()
            return
        }
        if !recovering {
            recovering = true
            let guardWork = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.markReady() }
            }
            recoveryWork = guardWork
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: guardWork)
        }
        let text = Self.canaryText
        let nsLength = (text as NSString).length
        _ = NSSpellChecker.shared.requestChecking(
            of: text,
            range: NSRange(location: 0, length: nsLength),
            types: HBTextView.spellingOnlyCheckingTypes,
            options: [:],
            inSpellDocumentWithTag: probeTag
        ) { [weak self] _, _, _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.recoverTimeoutBudget(remaining: remaining - 1)
                }
            }
        }
    }

    private func scheduleNextProbe() {
        guard !isReady, !recovering else { return }
        var usingOverride = false
        #if APP_CHECKS
        usingOverride = probeOverride != nil
        #endif
        let checker = NSSpellChecker.shared
        if !usingOverride, !checker.automaticallyIdentifiesLanguages,
           !checker.language().hasPrefix("en"), probeAttempt >= 2 {
            markReady()
            return
        }
        var delays = Self.retryDelays
        #if APP_CHECKS
        if let retryDelaysOverride { delays = retryDelaysOverride }
        #endif
        guard probeAttempt < delays.count else { return }
        let delay = delays[probeAttempt]
        probeAttempt += 1
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isReady else { return }
                self.retryWork = nil
                self.runCanaryProbe()
            }
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

extension HBTextView {
    /// Only orthography and spelling are requested: never grammar (no green underlines) and never autocorrection.
    static let spellingOnlyCheckingTypes: NSTextCheckingTypes =
        NSTextCheckingResult.CheckingType.orthography.rawValue
        | NSTextCheckingResult.CheckingType.spelling.rawValue

    /// Turns continuous spell checking on or off for the page. Reading mode and code/data files stay off
    /// and clear any existing underlines immediately; Edit mode checks only the visible range asynchronously.
    func setSpellChecking(_ enabled: Bool, delay: TimeInterval = 0) {
        spellScrollWork?.cancel()
        spellScrollWork = nil
        cancelRecentlyColdRecheck()
        spellCheckRequestID += 1
        pendingSpellCheckRange = nil
        lastCheckedVisibleRange = NSRange(location: 0, length: 0)
        isAutomaticSpellingCorrectionEnabled = false
        isGrammarCheckingEnabled = false
        let wasEnabled = isContinuousSpellCheckingEnabled
        isContinuousSpellCheckingEnabled = enabled
        if !enabled {
            spellReadyObserver = nil
            if wasEnabled || hasSpellingMarks, let storage = textStorage, storage.length > 0 {
                layoutManager?.removeTemporaryAttribute(.spellingState, forCharacterRange: NSRange(location: 0, length: storage.length))
            }
            hasSpellingMarks = false
            return
        }
        if window != nil {
            scheduleVisibleSpellCheck(delay: delay)
        }
    }

    func cancelRecentlyColdRecheck() {
        coldRecheckWork?.cancel()
        coldRecheckWork = nil
        coldRecheckRange = nil
        coldRecheckAttempts = 0
    }

    func cancelRecentlyColdRecheck(ifCoveredBy range: NSRange) {
        guard let pending = coldRecheckRange else {
            cancelRecentlyColdRecheck()
            return
        }
        if NSIntersectionRange(range, pending) == pending {
            cancelRecentlyColdRecheck()
        }
    }

    /// While `SpellService` is recently cold (first two minutes after a cold start or slow reply),
    /// AppKit's as-you-type XPC check can still time out and return an orthography-only empty reply.
    /// This coalesces a debounced paragraph re-check gated on a quick canary confirmation, costing
    /// nothing on warm sessions (`isRecentlyCold == false`).
    func scheduleRecentlyColdRecheck(around range: NSRange, delay: TimeInterval) {
        guard isContinuousSpellCheckingEnabled, window != nil,
              SpellService.shared.isReady, SpellService.shared.isRecentlyCold,
              let storage = textStorage, storage.length > 0 else { return }
        let ns = storage.string as NSString
        let clampedLoc = min(max(0, range.location), max(0, ns.length - 1))
        let clampedLen = min(range.length, max(0, ns.length - clampedLoc))
        var para = ns.paragraphRange(for: NSRange(location: clampedLoc, length: clampedLen))
        let cap = 16_000
        if para.length > cap {
            let end = wordContextEnd(after: para.location + cap, in: ns)
            para.length = min(ns.length, end) - para.location
        }
        if let existing = coldRecheckRange {
            coldRecheckRange = NSUnionRange(existing, para)
        } else {
            coldRecheckRange = para
        }
        coldRecheckAttempts = 0
        enqueueRecentlyColdRecheck(after: delay)
    }

    private func enqueueRecentlyColdRecheck(after delay: TimeInterval) {
        coldRecheckWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.coldRecheckWork = nil
                guard self.isContinuousSpellCheckingEnabled, self.window != nil,
                      let target = self.coldRecheckRange,
                      let storage = self.textStorage, storage.length > 0 else {
                    self.cancelRecentlyColdRecheck()
                    return
                }
                let clamped = NSIntersectionRange(target, NSRange(location: 0, length: storage.length))
                guard clamped.length > 0 else {
                    self.cancelRecentlyColdRecheck()
                    return
                }
                SpellService.shared.confirmResponsive { [weak self] alive in
                    guard let self, self.isContinuousSpellCheckingEnabled, self.window != nil else { return }
                    if alive {
                        guard let currentRange = self.coldRecheckRange,
                              let st = self.textStorage, st.length > 0 else { return }
                        let finalRange = NSIntersectionRange(currentRange, NSRange(location: 0, length: st.length))
                        self.coldRecheckRange = nil
                        self.coldRecheckAttempts = 0
                        if finalRange.length > 0 {
                            self.requestSpellCheck(in: finalRange, markAsVisible: false)
                        }
                    } else if self.coldRecheckAttempts < 8 {
                        self.coldRecheckAttempts += 1
                        self.enqueueRecentlyColdRecheck(after: 0.7)
                    } else {
                        self.cancelRecentlyColdRecheck()
                    }
                }
            }
        }
        coldRecheckWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func observeSpellServiceReady() {
        guard spellReadyObserver == nil else { return }
        spellReadyObserver = NotificationToken(NotificationCenter.default.addObserver(
            forName: SpellService.didBecomeReady, object: SpellService.shared, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.spellReadyObserver = nil
                guard self.isContinuousSpellCheckingEnabled else {
                    self.pendingSpellCheckRange = nil
                    return
                }
                self.lastCheckedVisibleRange = NSRange(location: 0, length: 0)
                if let pending = self.pendingSpellCheckRange {
                    self.pendingSpellCheckRange = nil
                    self.checkSpelling(in: pending)
                }
                if self.window != nil {
                    self.scheduleVisibleSpellCheck(delay: 0)
                }
            }
        })
    }

    func clearSpellingMarks(in range: NSRange) {
        guard let storage = textStorage, storage.length > 0 else { return }
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
        guard clamped.length > 0 else { return }
        layoutManager?.removeTemporaryAttribute(.spellingState, forCharacterRange: clamped)
    }

    func checkSpelling(in range: NSRange) {
        guard isContinuousSpellCheckingEnabled, let storage = textStorage, storage.length > 0 else { return }
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
        guard clamped.length > 0 else { return }
        if !SpellService.shared.isReady {
            pendingSpellCheckRange = clamped
            observeSpellServiceReady()
            SpellService.shared.ensureReady()
            return
        }
        requestSpellCheck(in: clamped, markAsVisible: false)
    }

    /// Schedules an asynchronous spell check of only the currently visible range so entering Edit or
    /// scrolling a large document never blocks on whole-document checking.
    func scheduleVisibleSpellCheck(delay: TimeInterval) {
        spellScrollWork?.cancel()
        guard isContinuousSpellCheckingEnabled, window != nil else {
            spellScrollWork = nil
            return
        }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.spellScrollWork = nil
                self.checkVisibleSpelling()
            }
        }
        spellScrollWork = work
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    func checkVisibleSpelling() {
        guard isContinuousSpellCheckingEnabled, window != nil,
              let storage = textStorage, storage.length > 0,
              let layoutManager, let textContainer else { return }
        if !SpellService.shared.isReady {
            observeSpellServiceReady()
            SpellService.shared.ensureReady()
            return
        }
        let rect = visibleRect.isEmpty ? bounds : visibleRect
        guard !rect.isEmpty else { return }
        let origin = textContainerOrigin
        let containerRect = rect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layoutManager.glyphRange(forBoundingRect: containerRect, in: textContainer)
        var chars = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        guard chars.length > 0 else { return }
        let ns = storage.string as NSString
        chars = ns.paragraphRange(for: chars)
        let cap = 16_000
        if chars.length > cap {
            let end = wordContextEnd(after: chars.location + cap, in: ns)
            chars.length = min(ns.length, end) - chars.location
        }
        if NSIntersectionRange(chars, lastCheckedVisibleRange) == chars { return }
        requestSpellCheck(in: chars, markAsVisible: true)
    }

    /// Runs an asynchronous spelling-only check through `NSSpellChecker.requestChecking` and applies
    /// filtered marks directly. Unlike `NSTextView.checkText(in:types:options:)`, this is not cancelled by
    /// toolbar/EditBar layout changes or `makeFirstResponder` and does not suppress words touching a
    /// non-typing caret (such as `{0, 0}` on entering Edit or the page caret after `sourceEdited`).
    private func requestSpellCheck(in range: NSRange, markAsVisible: Bool, coldRetryCount: Int = 0) {
        guard isContinuousSpellCheckingEnabled, let storage = textStorage, storage.length > 0 else { return }
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: storage.length))
        guard clamped.length > 0 else { return }
        let snapshot = (storage.string as NSString).substring(with: clamped)
        let prose = readText(in: clamped)
        let snapshotLength = prose.text.utf16.count
        guard snapshotLength > 0 else { return }

        spellCheckRequestID += 1
        let requestID = spellCheckRequestID
        let started = CFAbsoluteTimeGetCurrent()
        let generation = SpellService.shared.generation

        let tag = spellCheckerDocumentTag
        _ = NSSpellChecker.shared.requestChecking(
            of: prose.text,
            range: NSRange(location: 0, length: snapshotLength),
            types: Self.spellingOnlyCheckingTypes,
            options: [:],
            inSpellDocumentWithTag: tag
        ) { [weak self] _, results, _, _ in
            let elapsed = CFAbsoluteTimeGetCurrent() - started
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.spellCheckRequestID == requestID,
                          SpellService.shared.generation == generation else { return }
                    guard self.isContinuousSpellCheckingEnabled,
                          let storage = self.textStorage,
                          NSMaxRange(clamped) <= storage.length,
                          (storage.string as NSString).substring(with: clamped) == snapshot else { return }

                    if elapsed >= SpellService.slowReplyThreshold {
                        SpellService.shared.noteSlowOrColdResponse()
                    }

                    let spellingResults = results.filter { $0.resultType == .spelling }
                    if !spellingResults.isEmpty {
                        SpellService.shared.markReady()
                    } else if !SpellService.shared.isReady {
                        // Never trust or cache an empty-of-spelling reply before SpellService confirms AppleSpell is live.
                        self.observeSpellServiceReady()
                        SpellService.shared.ensureReady()
                        return
                    } else if SpellService.shared.isRecentlyCold
                        && elapsed >= SpellService.slowReplyThreshold
                        && coldRetryCount < 6
                        && snapshot.contains(where: \.isLetter) {
                        // A slow empty reply while recently cold may have timed out inside AppKit's XPC client:
                        // confirm the service is responsive and retry rather than trusting or caching it as clean.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                            MainActor.assumeIsolated {
                                guard let self, self.spellCheckRequestID == requestID,
                                      self.isContinuousSpellCheckingEnabled else { return }
                                SpellService.shared.confirmResponsive { [weak self] _ in
                                    guard let self, self.spellCheckRequestID == requestID,
                                          self.isContinuousSpellCheckingEnabled else { return }
                                    self.requestSpellCheck(in: clamped, markAsVisible: markAsVisible, coldRetryCount: coldRetryCount + 1)
                                }
                            }
                        }
                        return
                    }

                    if markAsVisible {
                        self.lastCheckedVisibleRange = clamped
                    }

                    self.layoutManager?.removeTemporaryAttribute(.spellingState, forCharacterRange: clamped)
                    let flag = NSAttributedString.SpellingState.spelling.rawValue
                    for result in spellingResults {
                        let pageRange = prose.onPage(result.range)
                        guard NSMaxRange(pageRange) <= storage.length else { continue }
                        if pageRange.length == result.range.length {
                            self.setSpellingState(flag, range: pageRange)
                        } else {
                            // Underline the word on both sides of each tag, never its markup.
                            storage.enumerateAttribute(HBKey.tag, in: pageRange) { tag, part, _ in
                                if tag == nil { self.setSpellingState(flag, range: part) }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Returns whether any character in `range` belongs to code, math, a link target, an inline HTML tag
    /// (`HBKey.tag`), or non-prose page chrome that must never be underlined or autocorrected.
    func shouldSkipSpelling(in range: NSRange) -> Bool {
        guard let storage = textStorage, storage.length > 0 else { return true }
        let whole = NSRange(location: 0, length: storage.length)
        let clamped = NSIntersectionRange(range, whole)
        guard clamped.length > 0 else { return true }
        let ns = storage.string as NSString
        var at = clamped.location
        let end = NSMaxRange(clamped)

        while at < end {
            let step = spellRun(at: at, in: clamped, storage: storage, text: ns)
            if step.skipped { return true }
            at = step.end
        }
        return false
    }

    func shouldSkipSpelling(at index: Int) -> Bool {
        guard let storage = textStorage, index >= 0, index < storage.length else { return true }
        return shouldSkipSpelling(in: NSRange(location: index, length: 1))
    }

    /// Classifies the attribute run at `index` within `bounds`, jumping over entire code blocks, code spans,
    /// and target-as-label links in a single `longestEffectiveRange` lookup.
    private func spellRun(at index: Int, in bounds: NSRange, storage: NSTextStorage, text: NSString) -> (end: Int, skipped: Bool, joinAcross: Bool) {
        let whole = NSRange(location: 0, length: storage.length)
        let limit = NSMaxRange(bounds)
        var run = NSRange()
        let attrs = storage.attributes(at: index, effectiveRange: &run)
        let runEnd = max(index + 1, min(NSMaxRange(run), limit))

        if let kind = attrs[HBKey.kind] as? String,
           kind == "code" || kind == "codefile" || kind == "widget" || kind == "sep" {
            var kindRun = NSRange()
            _ = storage.attribute(HBKey.kind, at: index, longestEffectiveRange: &kindRun, in: bounds)
            return (max(runEnd, min(NSMaxRange(kindRun), limit)), true, false)
        }
        if (attrs[HBKey.code] as? Bool) == true {
            var codeRun = NSRange()
            _ = storage.attribute(HBKey.code, at: index, longestEffectiveRange: &codeRun, in: bounds)
            return (max(runEnd, min(NSMaxRange(codeRun), limit)), true, false)
        }
        if attrs[HBKey.math] != nil
            || attrs[HBKey.marker] != nil
            || attrs[HBKey.shownForTag] != nil
            || attrs[HBKey.footnote] != nil
            || attrs[HBKey.definition] != nil {
            return (runEnd, true, false)
        }
        if let image = attrs[HBKey.image] as? InlineImage, image.placeholder != nil {
            return (runEnd, true, false)
        }
        if let mark = attrs[HBKey.tag] as? InlineTagMark {
            let span = fullTagRange(for: mark, at: index, in: storage)
            let raw = text.substring(with: span)
            if mark.isTag(raw) {
                let parsed = InlineTag(raw)
                let isBreak = parsed?.name == "br" || parsed?.name == "img"
                return (max(index + 1, min(NSMaxRange(span), limit)), true, !isBreak)
            }
        }
        // Inline HTML `<code>...</code>` and `<kbd>...</kbd>` render in a fixed-pitch font without HBKey.code.
        if let font = attrs[.font] as? NSFont, font.isFixedPitch {
            return (runEnd, true, false)
        }
        if let linkValue = attrs[.link],
           let target = (linkValue as? String) ?? (linkValue as? URL)?.absoluteString {
            var full = NSRange()
            _ = storage.attribute(.link, at: index, longestEffectiveRange: &full, in: whole)
            if SpellCheck.isLinkTarget(displayed: text.substring(with: full), target: target) {
                return (max(runEnd, min(NSMaxRange(full), limit)), true, false)
            }
        }
        return (runEnd, false, false)
    }

    /// Exact character index under a mouse event (without rounding to the following insertion boundary,
    /// so right-clicking the trailing edge of a code span still resolves inside that span).
    func clickedCharacterIndex(for event: NSEvent) -> Int? {
        guard let storage = textStorage, storage.length > 0,
              let layoutManager, let textContainer else { return nil }
        let local = convert(event.locationInWindow, from: nil)
        let origin = textContainerOrigin
        let textPoint = NSPoint(x: local.x - origin.x, y: local.y - origin.y)
        let index = layoutManager.characterIndex(for: textPoint, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
        return min(max(0, index), storage.length - 1)
    }

    /// Filters results from AppKit's live-typing text checking before marks or replacements apply.
    /// Note: `NSTextCheckingController` delivers `result.range` relative to its internal checked-substring
    /// offset (not always document-absolute), so range-based exclusions (`shouldSkipSpelling` and
    /// `isValidWordAcrossInlineTags`) run in `setSpellingState(_:range:)` where AppKit supplies exact
    /// document-absolute character ranges.
    func filterPageTextCheckingResults(_ results: [NSTextCheckingResult]) -> [NSTextCheckingResult] {
        results.filter { result in
            switch result.resultType {
            case .spelling:
                return isContinuousSpellCheckingEnabled
            case .grammar, .correction:
                return false
            default:
                return true
            }
        }
    }

    /// Prevents false-positive misspellings when hidden inline HTML tags split a single word
    /// (for example `un<b>be</b>lievable`, where `NSSpellChecker` sees `lievable` in raw storage).
    /// Pages without inline tags (`hasTags == false`) return immediately with zero work.
    func isValidWordAcrossInlineTags(_ range: NSRange) -> Bool {
        guard hasTags, let storage = textStorage, range.length > 0, NSMaxRange(range) <= storage.length else { return false }
        let ns = storage.string as NSString
        let touchesBefore = range.location > 0 && isValidNonBreakTag(at: range.location - 1, in: storage, text: ns)
        let touchesAfter = NSMaxRange(range) < storage.length && isValidNonBreakTag(at: NSMaxRange(range), in: storage, text: ns)
        guard touchesBefore || touchesAfter else { return false }

        let paragraph = ns.paragraphRange(for: range)
        let pStart = paragraph.location
        let pEnd = NSMaxRange(paragraph)

        func isWordUnit(_ unit: unichar) -> Bool {
            guard let scalar = UnicodeScalar(unit) else { return false }
            return CharacterSet.alphanumerics.contains(scalar) || scalar == "'" || scalar == "’"
        }

        var left = range.location
        while left > pStart {
            if let tagRange = validNonBreakTagRange(at: left - 1, in: storage, text: ns) {
                left = max(pStart, tagRange.location)
                continue
            }
            if !shouldSkipSpelling(at: left - 1), isWordUnit(ns.character(at: left - 1)) {
                left -= 1
                continue
            }
            break
        }

        var right = NSMaxRange(range)
        while right < pEnd {
            if let tagRange = validNonBreakTagRange(at: right, in: storage, text: ns) {
                right = min(pEnd, NSMaxRange(tagRange))
                continue
            }
            if !shouldSkipSpelling(at: right), isWordUnit(ns.character(at: right)) {
                right += 1
                continue
            }
            break
        }

        var joinedLength = 0
        var cursor = left
        while cursor < right {
            if let tagRange = validNonBreakTagRange(at: cursor, in: storage, text: ns) {
                cursor = min(right, NSMaxRange(tagRange))
                continue
            }
            joinedLength += 1
            cursor += 1
        }
        guard joinedLength > range.length else { return false }

        // Check the tag-joined word inside its enclosing paragraph context using the same `check()`
        // API and checking types as page underlines so language detection matches exactly.
        let ctxStart = max(pStart, paragraphContextStart(before: left, in: ns))
        let ctxEnd = min(pEnd, paragraphContextEnd(after: right, in: ns))
        let context = NSMutableString()
        var wordStartInContext = 0
        var wordEndInContext = 0
        cursor = ctxStart
        while cursor < ctxEnd {
            if cursor == left { wordStartInContext = context.length }
            if let tagRange = validNonBreakTagRange(at: cursor, in: storage, text: ns) {
                let next = min(ctxEnd, NSMaxRange(tagRange))
                if cursor < left && next >= left { wordStartInContext = context.length }
                if cursor < right && next >= right { wordEndInContext = context.length }
                cursor = next
                continue
            }
            context.append(ns.substring(with: NSRange(location: cursor, length: 1)))
            cursor += 1
            if cursor == right { wordEndInContext = context.length }
        }
        if wordEndInContext < wordStartInContext { wordEndInContext = context.length }
        let wordRange = NSRange(location: wordStartInContext, length: max(0, wordEndInContext - wordStartInContext))
        guard wordRange.length > 0 else { return false }
        let results = NSSpellChecker.shared.check(
            context as String,
            range: wordRange,
            types: Self.spellingOnlyCheckingTypes,
            options: nil,
            inSpellDocumentWithTag: spellCheckerDocumentTag,
            orthography: nil,
            wordCount: nil
        )
        return !results.contains { $0.resultType == .spelling && NSIntersectionRange($0.range, wordRange).length > 0 }
    }

    func isInValidTagJoinedWord(at index: Int) -> Bool {
        guard hasTags, let storage = textStorage, index >= 0, index < storage.length else { return false }
        let ns = storage.string as NSString
        func isWordUnit(_ unit: unichar) -> Bool {
            guard let scalar = UnicodeScalar(unit) else { return false }
            return CharacterSet.alphanumerics.contains(scalar) || scalar == "'" || scalar == "’"
        }
        guard isWordUnit(ns.character(at: index)) else { return false }
        var start = index
        while start > 0, !shouldSkipSpelling(at: start - 1), isWordUnit(ns.character(at: start - 1)) { start -= 1 }
        var end = index + 1
        while end < storage.length, !shouldSkipSpelling(at: end), isWordUnit(ns.character(at: end)) { end += 1 }
        return isValidWordAcrossInlineTags(NSRange(location: start, length: end - start))
    }

    private func fullTagRange(for mark: InlineTagMark, at index: Int, in storage: NSTextStorage) -> NSRange {
        var run = NSRange()
        _ = storage.attribute(HBKey.tag, at: index, effectiveRange: &run)
        var start = run.location
        while start > 0 {
            var before = NSRange()
            if (storage.attribute(HBKey.tag, at: start - 1, effectiveRange: &before) as? InlineTagMark) === mark {
                start = before.location
            } else {
                break
            }
        }
        var end = NSMaxRange(run)
        while end < storage.length {
            var after = NSRange()
            if (storage.attribute(HBKey.tag, at: end, effectiveRange: &after) as? InlineTagMark) === mark {
                end = NSMaxRange(after)
            } else {
                break
            }
        }
        return NSRange(location: start, length: end - start)
    }

    private func validNonBreakTagRange(at index: Int, in storage: NSTextStorage, text: NSString) -> NSRange? {
        guard let mark = storage.attribute(HBKey.tag, at: index, effectiveRange: nil) as? InlineTagMark else { return nil }
        let span = fullTagRange(for: mark, at: index, in: storage)
        let raw = text.substring(with: span)
        guard mark.isTag(raw), let parsed = InlineTag(raw), parsed.name != "br" && parsed.name != "img" else { return nil }
        return span
    }

    private func isValidNonBreakTag(at index: Int, in storage: NSTextStorage, text: NSString) -> Bool {
        validNonBreakTagRange(at: index, in: storage, text: text) != nil
    }

    /// Scans only non-skipped prose runs inside `searchRange` in bounded chunks using the same
    /// `NSSpellChecker.check` API and `spellingOnlyCheckingTypes` as `requestChecking`, so `⌘;` and
    /// the Spelling panel stop on the exact set of words the page underlines while skipping code blocks.
    private func firstProseMisspelling(
        in searchRange: NSRange,
        mustStayInside requiredContainer: NSRange? = nil,
        storage: NSTextStorage,
        text: NSString,
        checker: NSSpellChecker,
        tag: Int
    ) -> NSRange? {
        guard searchRange.length > 0 else { return nil }
        let searchStart = searchRange.location
        let searchEnd = NSMaxRange(searchRange)
        let wordStart = wordContextStart(before: searchStart, in: text)
        let wordEnd = wordContextEnd(after: searchEnd, in: text)
        let scanStart = paragraphContextStart(before: wordStart, in: text)
        let scanEnd = paragraphContextEnd(after: wordEnd, in: text)
        let scanBounds = NSRange(location: scanStart, length: scanEnd - scanStart)
        let chunkCap = 4_096

        var cursor = scanStart
        while cursor < wordEnd {
            let buffer = NSMutableString()
            var pieces: [ProsePiece] = []
            var checkStartInBuf = 0
            var passedWordStart = cursor >= wordStart
            var checkEndInBuf = 0
            var passedWordEnd = cursor >= wordEnd
            var lastWasSeparator = true

            while cursor < scanEnd {
                let step = spellRun(at: cursor, in: scanBounds, storage: storage, text: text)
                if step.skipped {
                    if !passedWordStart && step.end >= wordStart {
                        checkStartInBuf = buffer.length
                        passedWordStart = true
                    }
                    if !passedWordEnd && step.end >= wordEnd {
                        checkEndInBuf = buffer.length
                        passedWordEnd = true
                    }
                    if !step.joinAcross && buffer.length > 0 && !lastWasSeparator {
                        buffer.append("\n")
                        lastWasSeparator = true
                    }
                    cursor = step.end
                    let atWordBoundary = lastWasSeparator || cursor >= scanEnd || isSpellWordSeparator(text.character(at: cursor))
                    if buffer.length >= chunkCap && passedWordStart
                        && ((atWordBoundary && cursor + 256 < scanEnd) || buffer.length >= chunkCap + 4_096) {
                        break
                    }
                    continue
                }

                let remaining = max(0, chunkCap - buffer.length)
                let sliceEnd: Int
                if passedWordStart && step.end - cursor > remaining {
                    let target = min(step.end, cursor + max(1, remaining))
                    sliceEnd = min(step.end, paragraphContextEnd(after: target, in: text))
                } else {
                    sliceEnd = step.end
                }
                if !passedWordStart && sliceEnd >= wordStart {
                    checkStartInBuf = buffer.length + max(0, wordStart - cursor)
                    passedWordStart = true
                }
                if !passedWordEnd && sliceEnd >= wordEnd {
                    checkEndInBuf = buffer.length + max(0, wordEnd - cursor)
                    passedWordEnd = true
                }
                let len = sliceEnd - cursor
                let pieceStart = buffer.length
                pieces.append(ProsePiece(buf: pieceStart, source: cursor, length: len))
                buffer.append(text.substring(with: NSRange(location: cursor, length: len)))
                lastWasSeparator = isSpellWordSeparator(text.character(at: sliceEnd - 1))
                cursor = sliceEnd

                // Never break mid-word (even if `NSTextStorage` splits a uniform run at 32,768 characters
                // or inline formatting splits a word across attribute runs).
                let atWordBoundary = lastWasSeparator || cursor >= scanEnd || isSpellWordSeparator(text.character(at: cursor))
                if buffer.length >= chunkCap && passedWordStart
                    && ((atWordBoundary && cursor + 256 < scanEnd) || buffer.length >= chunkCap + 4_096) {
                    break
                }
            }

            if !passedWordEnd { checkEndInBuf = buffer.length }
            guard !pieces.isEmpty, passedWordStart, checkStartInBuf < checkEndInBuf else { continue }
            let chunkString = buffer as String
            let checkRange = NSRange(location: checkStartInBuf, length: checkEndInBuf - checkStartInBuf)

            spellingCheckCalls += 1
            let results = checker.check(
                chunkString,
                range: checkRange,
                types: Self.spellingOnlyCheckingTypes,
                options: nil,
                inSpellDocumentWithTag: tag,
                orthography: nil,
                wordCount: nil
            )
            for result in results where result.resultType == .spelling {
                SpellService.shared.markReady()
                let miss = result.range
                let pageStart = mapProseOffset(miss.location, isEnd: false, in: pieces)
                let pageEnd = mapProseOffset(NSMaxRange(miss), isEnd: true, in: pieces)
                let pageMiss = NSRange(location: pageStart, length: max(0, pageEnd - pageStart))

                if let container = requiredContainer {
                    if pageMiss.location >= NSMaxRange(container) { return nil }
                    if pageMiss.length > 0 && NSIntersectionRange(pageMiss, container) == pageMiss {
                        return pageMiss
                    }
                    continue
                }

                if pageMiss.location >= searchEnd { return nil }
                if NSMaxRange(pageMiss) <= searchStart || pageMiss.length == 0 {
                    continue
                }
                return pageMiss
            }
        }
        return nil
    }

    /// Steps to the next misspelled prose word on the page (used by `⌘;` Check Document Now and the
    /// Spelling and Grammar panel's Find Next), skipping code, math, link targets, inline HTML tags, and
    /// valid words split across inline tags. When `preferSelection` is true (`⌘:`), an already-selected
    /// misspelling is kept and shown in the panel first before advancing.
    func checkNextMisspelling(preferSelection: Bool = false) {
        guard isEditable, page?.canSpellCheck == true,
              let storage = textStorage, storage.length > 0 else { return }
        let ns = storage.string as NSString
        let total = ns.length
        let selected = selectedRange()
        let checker = NSSpellChecker.shared
        let tag = spellCheckerDocumentTag

        if preferSelection, selected.length > 0, selected.location < total {
            let clamped = NSIntersectionRange(selected, NSRange(location: 0, length: total))
            if clamped.length > 0,
               let hit = firstProseMisspelling(in: clamped, mustStayInside: clamped, storage: storage, text: ns, checker: checker, tag: tag) {
                setSelectedRange(hit)
                scrollRangeToVisible(hit)
                checker.updateSpellingPanel(withMisspelledWord: ns.substring(with: hit))
                return
            }
        }

        let start = min(NSMaxRange(selected), total)
        if start < total,
           let hit = firstProseMisspelling(in: NSRange(location: start, length: total - start), storage: storage, text: ns, checker: checker, tag: tag) {
            setSelectedRange(hit)
            scrollRangeToVisible(hit)
            checker.updateSpellingPanel(withMisspelledWord: ns.substring(with: hit))
            return
        }
        if start > 0,
           let hit = firstProseMisspelling(in: NSRange(location: 0, length: start), storage: storage, text: ns, checker: checker, tag: tag) {
            setSelectedRange(hit)
            scrollRangeToVisible(hit)
            checker.updateSpellingPanel(withMisspelledWord: ns.substring(with: hit))
            return
        }
        checker.updateSpellingPanel(withMisspelledWord: "")
    }
}

extension TableFieldEditor {
    func setSpellChecking(_ enabled: Bool) {
        cancelRecentlyColdCellRecheck()
        spellCheckRequestID += 1
        isAutomaticSpellingCorrectionEnabled = false
        isGrammarCheckingEnabled = false
        let wasEnabled = isContinuousSpellCheckingEnabled
        isContinuousSpellCheckingEnabled = enabled
        lastCheckedCellText = nil
        if !enabled {
            spellReadyObserver = nil
            if wasEnabled || hasSpellingMarks { clearAllSpellingMarks() }
            hasSpellingMarks = false
            return
        }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.checkCellSpellingIfNeeded() }
        }
    }

    func cancelRecentlyColdCellRecheck() {
        coldRecheckWork?.cancel()
        coldRecheckWork = nil
        coldRecheckAttempts = 0
    }

    func scheduleRecentlyColdCellRecheck(delay: TimeInterval) {
        guard isContinuousSpellCheckingEnabled, window != nil,
              SpellService.shared.isReady, SpellService.shared.isRecentlyCold,
              !string.isEmpty else { return }
        coldRecheckAttempts = 0
        enqueueRecentlyColdCellRecheck(after: delay)
    }

    private func enqueueRecentlyColdCellRecheck(after delay: TimeInterval) {
        coldRecheckWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.coldRecheckWork = nil
                guard self.isContinuousSpellCheckingEnabled, self.window != nil, !self.string.isEmpty else {
                    self.cancelRecentlyColdCellRecheck()
                    return
                }
                SpellService.shared.confirmResponsive { [weak self] alive in
                    guard let self, self.isContinuousSpellCheckingEnabled, self.window != nil else { return }
                    if alive {
                        self.coldRecheckAttempts = 0
                        self.lastCheckedCellText = nil
                        self.checkCellSpellingIfNeeded()
                    } else if self.coldRecheckAttempts < 8 {
                        self.coldRecheckAttempts += 1
                        self.enqueueRecentlyColdCellRecheck(after: 0.7)
                    } else {
                        self.cancelRecentlyColdCellRecheck()
                    }
                }
            }
        }
        coldRecheckWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func observeSpellServiceReady() {
        guard spellReadyObserver == nil else { return }
        spellReadyObserver = NotificationToken(NotificationCenter.default.addObserver(
            forName: SpellService.didBecomeReady, object: SpellService.shared, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.spellReadyObserver = nil
                guard self.isContinuousSpellCheckingEnabled, self.window != nil else { return }
                self.lastCheckedCellText = nil
                self.checkCellSpellingIfNeeded()
            }
        })
    }

    private func isNonBreakTagRange(_ range: NSRange, in text: NSString) -> Bool {
        let raw = text.substring(with: range)
        guard let tag = InlineTag(raw) else { return false }
        return tag.name != "br" && tag.name != "img" && tag.name != "code" && tag.name != "kbd"
    }

    private func firstCellProseMisspelling(
        in searchRange: NSRange,
        mustStayInside requiredContainer: NSRange? = nil,
        text: NSString,
        ignored: [NSRange],
        checker: NSSpellChecker,
        tag: Int
    ) -> NSRange? {
        guard searchRange.length > 0 else { return nil }
        let searchStart = searchRange.location
        let searchEnd = NSMaxRange(searchRange)
        let wordStart = wordContextStart(before: searchStart, in: text)
        let wordEnd = wordContextEnd(after: searchEnd, in: text)
        let scanStart = paragraphContextStart(before: wordStart, in: text)
        let scanEnd = paragraphContextEnd(after: wordEnd, in: text)

        let buffer = NSMutableString()
        var pieces: [ProsePiece] = []
        var checkStartInBuf = 0
        var passedWordStart = scanStart >= wordStart
        var checkEndInBuf = 0
        var passedWordEnd = scanStart >= wordEnd
        var cursor = scanStart
        var lastWasSeparator = true

        // Advance to the first ignored range that ends after `scanStart`.
        var ignIndex = 0
        while ignIndex < ignored.count && NSMaxRange(ignored[ignIndex]) <= scanStart {
            ignIndex += 1
        }

        func appendProse(from start: Int, to end: Int) {
            guard end > start else { return }
            if !passedWordStart && end >= wordStart {
                checkStartInBuf = buffer.length + max(0, wordStart - start)
                passedWordStart = true
            }
            if !passedWordEnd && end >= wordEnd {
                checkEndInBuf = buffer.length + max(0, wordEnd - start)
                passedWordEnd = true
            }
            pieces.append(ProsePiece(buf: buffer.length, source: start, length: end - start))
            buffer.append(text.substring(with: NSRange(location: start, length: end - start)))
            let lastUnit = text.character(at: end - 1)
            lastWasSeparator = UnicodeScalar(lastUnit).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
        }

        while cursor < scanEnd {
            if ignIndex < ignored.count && ignored[ignIndex].location < scanEnd {
                let ign = ignored[ignIndex]
                ignIndex += 1
                let proseEnd = min(ign.location, scanEnd)
                if proseEnd > cursor { appendProse(from: cursor, to: proseEnd) }
                let skipEnd = min(NSMaxRange(ign), scanEnd)
                if !passedWordStart && skipEnd >= wordStart {
                    checkStartInBuf = buffer.length
                    passedWordStart = true
                }
                if !passedWordEnd && skipEnd >= wordEnd {
                    checkEndInBuf = buffer.length
                    passedWordEnd = true
                }
                if !isNonBreakTagRange(ign, in: text) && buffer.length > 0 && !lastWasSeparator {
                    buffer.append("\n")
                    lastWasSeparator = true
                }
                cursor = max(cursor, skipEnd)
            } else {
                appendProse(from: cursor, to: scanEnd)
                cursor = scanEnd
            }
        }

        if !passedWordEnd { checkEndInBuf = buffer.length }
        guard !pieces.isEmpty, passedWordStart, checkStartInBuf < checkEndInBuf else { return nil }
        let chunkString = buffer as String
        let checkRange = NSRange(location: checkStartInBuf, length: checkEndInBuf - checkStartInBuf)

        spellingCheckCalls += 1
        let results = checker.check(
            chunkString,
            range: checkRange,
            types: HBTextView.spellingOnlyCheckingTypes,
            options: nil,
            inSpellDocumentWithTag: tag,
            orthography: nil,
            wordCount: nil
        )
        for result in results where result.resultType == .spelling {
            SpellService.shared.markReady()
            let miss = result.range
            let cellStart = mapProseOffset(miss.location, isEnd: false, in: pieces)
            let cellEnd = mapProseOffset(NSMaxRange(miss), isEnd: true, in: pieces)
            let cellMiss = NSRange(location: cellStart, length: max(0, cellEnd - cellStart))

            if let container = requiredContainer {
                if cellMiss.location >= NSMaxRange(container) { return nil }
                if cellMiss.length > 0 && NSIntersectionRange(cellMiss, container) == cellMiss {
                    return cellMiss
                }
                continue
            }

            if cellMiss.location >= searchEnd { return nil }
            if NSMaxRange(cellMiss) <= searchStart || cellMiss.length == 0 {
                continue
            }
            return cellMiss
        }
        return nil
    }

    /// Steps to the next misspelled prose word in the active table cell or callout body, skipping inline code,
    /// fenced code, math, link targets, and inline HTML tags in its Markdown source.
    func checkNextCellMisspelling(preferSelection: Bool = false) {
        guard isEditable else { return }
        let full = string
        let ns = full as NSString
        let total = ns.length
        guard total > 0 else { return }
        let ignored = ignoredMarkdownRanges()
        let selected = selectedRange()
        let checker = NSSpellChecker.shared
        let tag = spellCheckerDocumentTag

        if preferSelection, selected.length > 0, selected.location < total {
            let clamped = NSIntersectionRange(selected, NSRange(location: 0, length: total))
            if clamped.length > 0,
               let hit = firstCellProseMisspelling(in: clamped, mustStayInside: clamped, text: ns, ignored: ignored, checker: checker, tag: tag) {
                setSelectedRange(hit)
                scrollRangeToVisible(hit)
                checker.updateSpellingPanel(withMisspelledWord: ns.substring(with: hit))
                return
            }
        }

        let start = min(NSMaxRange(selected), total)
        if start < total,
           let hit = firstCellProseMisspelling(in: NSRange(location: start, length: total - start), text: ns, ignored: ignored, checker: checker, tag: tag) {
            setSelectedRange(hit)
            scrollRangeToVisible(hit)
            checker.updateSpellingPanel(withMisspelledWord: ns.substring(with: hit))
            return
        }
        if start > 0,
           let hit = firstCellProseMisspelling(in: NSRange(location: 0, length: start), text: ns, ignored: ignored, checker: checker, tag: tag) {
            setSelectedRange(hit)
            scrollRangeToVisible(hit)
            checker.updateSpellingPanel(withMisspelledWord: ns.substring(with: hit))
            return
        }
        checker.updateSpellingPanel(withMisspelledWord: "")
    }

    func ignoredMarkdownRanges() -> [NSRange] {
        let current = string
        if cachedIgnored.text != current {
            cachedIgnored = (current, SpellCheck.ignoredRanges(in: current))
        }
        return cachedIgnored.ranges
    }

    /// Filters live-typing results by type; range-based Markdown exclusions run in `setSpellingState(_:range:)`
    /// where AppKit supplies exact document-absolute character ranges rather than checked-substring-relative offsets.
    func filterTableTextCheckingResults(_ results: [NSTextCheckingResult]) -> [NSTextCheckingResult] {
        results.filter { result in
            switch result.resultType {
            case .spelling:
                return isContinuousSpellCheckingEnabled
            case .grammar, .correction:
                return false
            default:
                return true
            }
        }
    }

    func isIgnoredForSpelling(atEvent event: NSEvent) -> Bool {
        let text = string as NSString
        guard text.length > 0 else { return true }
        let ignored = ignoredMarkdownRanges()
        guard !ignored.isEmpty else { return false }
        let local = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: local)
        if index < text.length, SpellCheck.contains(index, in: ignored) { return true }
        if index > 0 {
            let atEndOrSpace = index >= text.length || CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(text.character(at: index)) ?? " ")
            if atEndOrSpace, SpellCheck.contains(index - 1, in: ignored) { return true }
        }
        return false
    }

    func checkCellSpellingIfNeeded(coldRetryCount: Int = 0) {
        guard isContinuousSpellCheckingEnabled, window != nil else { return }
        let current = string
        guard !current.isEmpty, current != lastCheckedCellText else { return }
        if !SpellService.shared.isReady {
            observeSpellServiceReady()
            SpellService.shared.ensureReady()
            return
        }
        let ns = current as NSString
        let cap = 16_000
        let length = ns.length > cap ? min(ns.length, wordContextEnd(after: cap, in: ns)) : ns.length
        let snapshot = ns.substring(with: NSRange(location: 0, length: length))

        spellCheckRequestID += 1
        let requestID = spellCheckRequestID
        let started = CFAbsoluteTimeGetCurrent()
        let generation = SpellService.shared.generation

        let tag = spellCheckerDocumentTag
        _ = NSSpellChecker.shared.requestChecking(
            of: snapshot,
            range: NSRange(location: 0, length: (snapshot as NSString).length),
            types: HBTextView.spellingOnlyCheckingTypes,
            options: [:],
            inSpellDocumentWithTag: tag
        ) { [weak self] _, results, _, _ in
            let elapsed = CFAbsoluteTimeGetCurrent() - started
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.spellCheckRequestID == requestID,
                          SpellService.shared.generation == generation else { return }
                    guard self.isContinuousSpellCheckingEnabled, self.string == current else { return }

                    if elapsed >= SpellService.slowReplyThreshold {
                        SpellService.shared.noteSlowOrColdResponse()
                    }

                    let spellingResults = results.filter { $0.resultType == .spelling }
                    if !spellingResults.isEmpty {
                        SpellService.shared.markReady()
                    } else if !SpellService.shared.isReady {
                        self.observeSpellServiceReady()
                        SpellService.shared.ensureReady()
                        return
                    } else if SpellService.shared.isRecentlyCold
                        && elapsed >= SpellService.slowReplyThreshold
                        && coldRetryCount < 6
                        && snapshot.contains(where: \.isLetter) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                            MainActor.assumeIsolated {
                                guard let self, self.spellCheckRequestID == requestID,
                                      self.isContinuousSpellCheckingEnabled, self.string == current else { return }
                                SpellService.shared.confirmResponsive { [weak self] _ in
                                    guard let self, self.spellCheckRequestID == requestID,
                                          self.isContinuousSpellCheckingEnabled, self.string == current else { return }
                                    self.checkCellSpellingIfNeeded(coldRetryCount: coldRetryCount + 1)
                                }
                            }
                        }
                        return
                    }

                    self.lastCheckedCellText = current
                    self.clearAllSpellingMarks()
                    let ignored = self.ignoredMarkdownRanges()
                    let flag = NSAttributedString.SpellingState.spelling.rawValue
                    for result in spellingResults {
                        guard NSMaxRange(result.range) <= (self.string as NSString).length,
                              !SpellCheck.intersects(result.range, anyOf: ignored) else { continue }
                        self.setSpellingState(flag, range: result.range)
                    }
                }
            }
        }
    }

    private func clearAllSpellingMarks() {
        if let tlm = textLayoutManager, let tcm = tlm.textContentManager {
            tlm.removeRenderingAttribute(.spellingState, for: tcm.documentRange)
        } else if let storage = textStorage, storage.length > 0 {
            layoutManager?.removeTemporaryAttribute(.spellingState, forCharacterRange: NSRange(location: 0, length: storage.length))
        }
    }
}
