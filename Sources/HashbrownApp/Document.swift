import SwiftUI
import UniformTypeIdentifiers

/// A document's text, held by reference and shared by every copy of the document SwiftUI keeps.
///
/// SwiftUI takes each write to a FileDocument for an edit by the person: it records an undo step, and the undo
/// step marks the window edited a moment later (for a window in the background, when it next comes forward).
/// The page keeps its own undo steps and marks the window itself, and a reload after another app changed the
/// file is no edit at all: marked edited by one, a window ignored the file's next change, and autosave then
/// refused to save over it. So the text changes here, where SwiftUI doesn't look.
final class DocumentContents: @unchecked Sendable {
    // SwiftUI may write the file from another thread while the page goes on editing.
    private let lock = NSLock()
    private var current: String
    /// The file's own bytes, written back as they are until the first edit.
    private var pristine: Data?

    init(text: String, pristine: Data?) {
        current = text
        self.pristine = pristine
    }

    var text: String { lock.withLock { current } }

    /// What saving writes.
    var data: Data { lock.withLock { pristine ?? Data(current.utf8) } }

    /// The person changed the page.
    func edited(_ text: String) {
        lock.withLock {
            current = text
            pristine = nil
        }
    }

    /// Another app changed the file, and this is what it holds now.
    func reloaded(_ text: String) {
        lock.withLock {
            current = text
            pristine = Data(text.utf8)
        }
    }
}

struct HashbrownDocument: FileDocument {
    let contents: DocumentContents
    /// The file isn't valid UTF-8, so the text shown is a lossy decode and must never be saved over it.
    var lossy = false

    var text: String { contents.text }

    static var readableContentTypes: [UTType] { DocumentTypes.readable }
    static var writableContentTypes: [UTType] { DocumentTypes.readable }

    init(text: String = "") {
        let start: String
        if !text.isEmpty {
            start = text
        } else if let pending = PendingDocument.take() {
            start = pending
        } else if !UserDefaults.hashbrown.bool(forKey: "HBWelcomed") {
            start = WelcomeDocument.text
            UserDefaults.hashbrown.set(true, forKey: "HBWelcomed")
        } else {
            start = ""
        }
        contents = DocumentContents(text: start, pristine: nil)
    }

    init(configuration: ReadConfiguration) throws {
        // Asking a link or a folder for its contents raises, and a raise inside a click left the window deaf to
        // every click after it (the owner's Mac, 2026-12-09).
        guard configuration.file.isRegularFile else { throw CocoaError(.fileReadCorruptFile) }
        let data = configuration.file.regularFileContents ?? Data()
        let ext = configuration.contentType.preferredFilenameExtension
        let prepared = FilePrep.prepare(data: data, filename: ext.map { "file.\($0)" } ?? "file.md")
        contents = DocumentContents(text: prepared.text, pristine: data)
        lossy = String(data: data, encoding: .utf8) == nil
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: contents.data)
    }
}

enum PendingDocument {
    private static var text: String?
    static func prepare(_ value: String) { text = value }
    static func take() -> String? {
        defer { text = nil }
        return text
    }
}

enum DocumentTypes {
    /// Markdown first: a new page is Markdown, and Save starts on the first type. Each type once, and in
    /// Info.plist each document type names exactly one of them. With "Markdown" also naming Quarto and "Text"
    /// also naming source code, and some types listed twice, the Save panel's format menu started on JSON
    /// for a new page (seen on macOS 26.5; with one name per type it starts on Markdown).
    static var readable: [UTType] {
        var types: [UTType] = [UTType(importedAs: "net.daringfireball.markdown"), .plainText, .text, .json, .xml, .html, .sourceCode, .shellScript]
        let extensions = [
            "md", "markdown", "mdown", "mkd", "mkdn", "qmd", "txt", "log", "csv",
            "json", "jsonl", "ndjson", "yaml", "yml", "swift", "py", "js", "ts", "tsx", "jsx", "go",
            "rs", "rb", "java", "c", "h", "cpp", "css", "html", "htm", "sh", "zsh", "toml",
            "ini", "xml", "sql"
        ]
        for ext in extensions {
            if let type = UTType(filenameExtension: ext), !types.contains(type) { types.append(type) }
        }
        return types
    }
}
