import AppKit
import SwiftUI

/// Newest first. The review point is one of the retained versions, never an extra hidden copy.
struct LocalHistory: Codable {
    enum Origin: String, Codable {
        case opened = "Opened"
        case saved = "Saved"
        case outside = "Changed outside Hashbrown"
    }

    struct Version: Identifiable, Codable {
        let id: UUID
        let date: Date
        let origin: Origin
        let contents: Data
        var text: String { String(decoding: contents, as: UTF8.self) }
        var timestamp: String { date.formatted(date: .abbreviated, time: .standard) }

        init(_ text: String, _ origin: Origin) {
            id = UUID()
            date = Date()
            self.origin = origin
            contents = Data(text.utf8)
        }
    }

    static let budget = 16 * 1024 * 1024 - 16 * 1024
    private(set) var versions: [Version] = []
    private(set) var baseline: UUID?
    var enabled = true
    var reviewed = false
    init(enabled: Bool = true) { self.enabled = enabled }
    var reference: Version? { versions.first { $0.id == baseline } }

    @discardableResult
    mutating func record(_ version: Version, review: Bool = false) -> Bool {
        guard enabled, version.contents.count <= Self.budget else { return false }
        let changed = versions.first?.contents != version.contents
        if changed { versions.insert(version, at: 0) }
        if baseline == nil || review {
            baseline = versions.first?.id
            reviewed = review
        }
        var bytes = versions.reduce(0) { $0 + $1.contents.count }
        while versions.count > 30 || bytes > Self.budget {
            // Keep the newest saves, then thin out older bursts before losing an earlier session.
            let burst = versions.indices.dropFirst(min(10, max(1, versions.count / 3))).dropLast().first {
                versions[$0].id != baseline && versions[$0].date.timeIntervalSince(versions[$0 + 1].date) < 300
            }
            guard let index = burst ?? versions.lastIndex(where: { $0.id != baseline }) else { break }
            bytes -= versions.remove(at: index).contents.count
        }
        return changed || review
    }
}

extension PageController {
    var localReview: String? {
        guard let localHistory else { return nil }
        if let pickedVersion { return "Changes since \(pickedVersion.timestamp)" }
        if !localHistory.enabled { return "Changes this session" }
        return localHistory.reviewed ? "Changes since review" : "Changes since first opening"
    }

    var pickedVersion: LocalHistory.Version? {
        guard let selectedLocalID else { return nil }
        return localHistory?.versions.first { $0.id == selectedLocalID }
    }

    var canMarkReviewed: Bool {
        localHistory != nil && localBase != sourceText && windowDocument?.isDocumentEdited != true && sourceText == lastDiskText
    }

    var historyLimited: Bool {
        guard let localHistory, localHistory.enabled, let lastDiskText else { return false }
        return localHistory.versions.first?.contents.count != lastDiskText.utf8.count ||
            localHistory.versions.first?.contents.elementsEqual(lastDiskText.utf8) != true
    }

    /// Before Git answers, hold the observations in memory. Never write a Git document to local history.
    func observeVersion(_ text: String, origin: LocalHistory.Origin) {
        guard kind == .markdown, let fileURL, lastDiskText != text else { return }
        lastDiskText = text
        if localBase == nil { localBase = text }
        guard !lossy, !tracked, text.utf8.count <= LocalHistory.budget, localHistory?.enabled != false else { return }
        let version = LocalHistory.Version(text, origin)
        guard var history = localHistory else {
            pendingHistory.record(version)
            return
        }
        if history.record(version) {
            localHistory = history
            PageMemory(fileURL).saveHistory(history)
            if selectedLocalID != nil && pickedVersion == nil { selectLocal(nil) }
        }
    }

    func confirmedSave(_ text: String) {
        guard text == rawText else { return }
        observeVersion(text, origin: .saved)
    }

    func beginLocalHistory(_ stored: LocalHistory, file: URL) {
        var history = stored
        var changed = false
        if pendingHistory.versions.isEmpty, let lastDiskText, lastDiskText.utf8.count <= LocalHistory.budget {
            changed = history.record(.init(lastDiskText, .opened))
        }
        for version in pendingHistory.versions.reversed() {
            if history.record(version) { changed = true }
        }
        pendingHistory = LocalHistory()
        if changed { PageMemory(file).saveHistory(history) }
        localHistory = history
        localBase = history.reference?.text ?? localBase ?? lastDiskText
    }

    func selectLocal(_ id: UUID?) {
        guard localHistory != nil else { return }
        selectedLocalID = id
        headText = pickedVersion?.text ?? localBase
        headBlocks = nil
        selectedReviewEdit = 0
        compareWithHead()
    }

    func markReviewed() {
        guard canMarkReviewed, let fileURL, var history = localHistory, let disk = lastDiskText else { return }
        if history.enabled {
            guard history.record(.init(disk, .saved), review: true) else { NSSound.beep(); return }
            PageMemory(fileURL).saveHistory(history)
            localHistory = history
        }
        localBase = disk
        selectLocal(nil)
    }

    func resetHistory(enabled: Bool) {
        guard localHistory != nil, !historyUnreadable, let fileURL, let disk = lastDiskText else { return }
        var history = LocalHistory()
        history.enabled = enabled
        if enabled { history.record(.init(disk, .opened)) }
        PageMemory(fileURL).saveHistory(history)
        localHistory = history
        localBase = disk
        selectLocal(nil)
    }

    var restorableVersion: LocalHistory.Version? {
        guard !lossy, !editing, let version = pickedVersion ?? localHistory?.reference,
              !version.contents.elementsEqual(rawText.utf8) else { return nil }
        return version
    }

    func restoreVersion(_ id: UUID) {
        guard let version = restorableVersion, version.id == id else { return }
        showHistory = false
        showDiff = false
        selectedLocalID = nil
        headText = localBase
        headBlocks = nil
        applyDocumentEdit(version.text, name: "Restore Version")
        compareWithHead()
    }
}
