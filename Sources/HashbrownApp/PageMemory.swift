import AppKit
import CryptoKit

struct PageOptions: Codable, Equatable {
    var fontFamily: String?
    var imageWidths: [String: Double] = [:]
}

/// Path identity survives atomic replacement. Clearing history leaves display choices alone.
struct PageMemory {
    private let folder: URL
    private let key: String

    init(_ file: URL) {
        let id = Bundle.main.bundleIdentifier ?? "Hashbrown"
        folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/\(id)/Pages", isDirectory: true)
        key = Self.digest(file.standardizedFileURL.path)
    }

    static func digest(_ string: String) -> String {
        SHA256.hash(data: Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private var optionsFile: URL { folder.appendingPathComponent(key + ".json") }
    private var historyFile: URL { folder.appendingPathComponent(key + ".history") }
    private static let queue = DispatchQueue(label: "Hashbrown.LocalHistory", qos: .utility)

    static func finishWrites() { queue.sync {} }

    private func write(_ data: Data?, to url: URL) throws {
        guard let data else {
            do { try FileManager.default.removeItem(at: url) }
            catch CocoaError.fileNoSuchFile { }
            return
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
    }

    func options() -> PageOptions {
        guard let data = try? Data(contentsOf: optionsFile),
              let value = try? JSONDecoder().decode(PageOptions.self, from: data) else { return PageOptions() }
        return value
    }

    func save(_ options: PageOptions) throws {
        try write(options == PageOptions() ? nil : JSONEncoder().encode(options), to: optionsFile)
    }

    /// Reads follow writes even if the file closes and immediately opens in another tab.
    func history() throws -> LocalHistory {
        try Self.queue.sync {
            do {
                let data = try Data(contentsOf: historyFile)
                return try PropertyListDecoder().decode(LocalHistory.self, from: data)
            } catch CocoaError.fileReadNoSuchFile {
                return LocalHistory()
            }
        }
    }

    func saveHistory(_ history: LocalHistory) {
        Self.queue.async {
            do {
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                try write(encoder.encode(history), to: historyFile)
            } catch {
                DispatchQueue.main.async { NSApp.presentError(error) }
            }
        }
    }
}

extension PageController {
    func updatePageOptions(_ change: (inout PageOptions) -> Void) {
        var next = pageOptions
        change(&next)
        guard next != pageOptions else { return }
        if let fileURL {
            do { try PageMemory(fileURL).save(next) }
            catch { NSApp.presentError(error); return }
        }
        pageOptions = next
        rebuild(keepUndo: true)
    }

    /// A blank tab can have a resized picture before it gets its first filename.
    /// A sidebar pick, even in that tab, always takes the other file's own choices.
    func loadPageOptions(for url: URL?, carryingOptions: Bool) {
        let old = pageOptions
        pageOptions = PageOptions()
        guard let url else { return }
        let memory = PageMemory(url)
        if carryingOptions, old != PageOptions() {
            do { try memory.save(old) }
            catch { NSApp.presentError(error) }
            pageOptions = old
        } else {
            pageOptions = memory.options()
        }
    }
}
