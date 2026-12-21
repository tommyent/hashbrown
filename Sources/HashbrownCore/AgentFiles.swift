import CryptoKit
import Foundation

/// The coding agent a file came from: what `hashbrown open` finds out about whoever ran it, and what the
/// From agents window groups its files by.
public enum AgentFamily: String, Codable, CaseIterable, Sendable {
    case claude, codex, grok, gemini, opencode, other

    /// The family a program's name says, as it's run (`claude`, `codex`, `agy`…).
    public static func program(_ name: String) -> AgentFamily? {
        switch (name as NSString).lastPathComponent.lowercased() {
        case "claude": .claude
        case "codex": .codex
        case "grok": .grok
        case "agy", "antigravity", "gemini": .gemini
        case "opencode": .opencode
        default: nil
        }
    }

    /// The first family named in some words (`codex-test`, `claude-code_2-1`), by the words programs are run by.
    public static func named(in text: String?) -> AgentFamily? {
        guard let text else { return nil }
        let words = text.lowercased().split { !$0.isLetter }.map(String.init)
        return words.lazy.compactMap { program($0) ?? ($0 == "openai" ? .codex : nil) }.first
    }
}

public struct AgentSender: Codable, Equatable, Hashable, Sendable {
    /// What the sidebar groups by and shows: the name it gave, its Rex pane's, its own `--name`, or its family's.
    public var name: String
    public var family: AgentFamily
    /// The model as a word (Opus, Sol, Neon…), when it's known.
    public var model: String?

    public init(name: String, family: AgentFamily, model: String? = nil) {
        self.name = name
        self.family = family
        self.model = model
    }

    /// The models agents run, by the word each one's name has; the family that runs each.
    static let models: [(word: String, family: AgentFamily)] = [
        ("opus", .claude), ("sonnet", .claude), ("haiku", .claude), ("fable", .claude),
        ("sol", .codex), ("astra", .codex), ("terra", .codex), ("neon", .gemini),
    ]

    /// A model's name as its word: `claude-opus-5-5` is Opus, `gpt-6.2-sol` Sol, `gemini-4-neon-high` Neon.
    /// One with none of the words is shown as it was given.
    public static func modelWord(_ model: String?) -> String? {
        guard let model = model?.trimmingCharacters(in: .whitespaces), !model.isEmpty else { return nil }
        let words = model.lowercased().split { !$0.isLetter }.map(String.init)
        guard let known = words.lazy.compactMap({ word in models.first { $0.word == word } }).first else { return model }
        return known.word.prefix(1).uppercased() + known.word.dropFirst()
    }

    static func modelFamily(_ model: String?) -> AgentFamily? {
        guard let word = modelWord(model)?.lowercased() else { return nil }
        return models.first { $0.word == word }?.family
    }

    /// What a process's arguments say about it, if it's an agent: its family, `--name` and `--model` (`-m`).
    /// A program run by `node` or `bun` is named by its script.
    public static func agent(_ argv: [String]) -> (family: AgentFamily, name: String?, model: String?)? {
        guard let first = argv.first else { return nil }
        var family = AgentFamily.program(first)
        if family == nil, ["node", "bun", "deno"].contains((first as NSString).lastPathComponent), argv.count > 1 {
            family = AgentFamily.program(argv[1])
        }
        guard let family else { return nil }
        func value(_ names: String...) -> String? {
            for (index, argument) in argv.enumerated().dropFirst() {
                for name in names {
                    if argument == name, index + 1 < argv.count { return argv[index + 1] }
                    if argument.hasPrefix(name + "=") { return String(argument.dropFirst(name.count + 1)) }
                }
            }
            return nil
        }
        return (family, value("--name"), value("--model", "-m"))
    }

    /// Who ran `hashbrown open`, each source skipped when it says nothing: the name given with `--from`, the
    /// Rex pane's label (not `shell`), the agent's own `--name`, then its family's. `processes` is the argv of
    /// each process above the command, nearest first; the first that is an agent counts. The family is the
    /// model's given with `--model`, else one named by `--from`, else the agent's, else `AI_AGENT`'s.
    public static func detect(from: String?, model: String?, paneLabel: String?, processes: [[String]], aiAgent: String?) -> AgentSender {
        let agent = processes.lazy.compactMap(agent).first
        let given = from?.trimmingCharacters(in: .whitespaces).nonEmpty
        let pane = paneLabel?.trimmingCharacters(in: .whitespaces).nonEmpty.flatMap { $0.lowercased() == "shell" ? nil : $0 }
        let family = modelFamily(model) ?? AgentFamily.named(in: given) ?? agent?.family ?? AgentFamily.named(in: aiAgent)
            ?? AgentFamily.named(in: pane) ?? .other
        let name = given ?? pane ?? agent?.name?.nonEmpty ?? (family == .other ? "Command line" : family.rawValue)
        // The agent's own model only for its own family: `--from codex-test` from inside Claude isn't Opus.
        let own = family == agent?.family ? agent?.model : nil
        return AgentSender(name: name, family: family, model: modelWord(model ?? own))
    }
}

/// One file an agent opened, as the From agents window keeps it.
public struct AgentRecord: Codable, Equatable, Sendable {
    /// The file as the agent named it.
    public var path: String
    public var sender: AgentSender
    /// When it arrived, in seconds since 1970.
    public var opened: Double
    /// Where its safety copy is, for a file in a temporary folder.
    public var copy: String?
    /// The file's modification date when it was marked read: it's read while the file still has that date.
    public var read: Double?
    /// The name Hashbrown shows for it, given with Rename Tab; the agent's file keeps its own.
    public var name: String?
    /// The Rex pane it was sent from (`REX_BLOCK`), which the chat about it types into.
    public var pane: String?
    /// The text as someone other than Hashbrown last wrote it, without its comments (`AgentFiles.fingerprint`).
    public var written: String?
    /// The file's date after Hashbrown's own last save of it.
    public var saved: Double?

    public init(path: String, sender: AgentSender, opened: Double, copy: String? = nil, read: Double? = nil, name: String? = nil, pane: String? = nil) {
        self.path = path
        self.sender = sender
        self.opened = opened
        self.copy = copy
        self.read = read
        self.name = name
        self.pane = pane
    }

    /// What its tab and its row say: the name it was given, else the file's.
    public var shownName: String { name ?? URL(fileURLWithPath: path).lastPathComponent }
}

public enum AgentFiles {
    /// How many files the record keeps, newest first.
    public static let limit = 500

    /// The folders macOS and the shell empty: a file in one is copied as it arrives.
    public static func isTemporary(_ path: String, tmpdir: String? = ProcessInfo.processInfo.environment["TMPDIR"]) -> Bool {
        let roots = ["/tmp/", "/private/tmp/", "/var/folders/", "/private/var/folders/"]
            + (tmpdir.flatMap { $0.isEmpty ? nil : [$0.hasSuffix("/") ? $0 : $0 + "/"] } ?? [])
        return roots.contains { path.hasPrefix($0) }
    }

    /// Where a temporary file's first copy goes: `<folder>/From agents/<sender>/<its own name>`, or with Finder's
    /// number (`REPORT 2.md`, `REPORT 3.md`) when another file has that name there (`taken`). The record keeps
    /// the place: the same file's later copies go there, and a copy is found by its record, never by its name.
    public static func copyURL(for path: String, sender: AgentSender, in folder: URL, taken: (URL) -> Bool) -> URL {
        let file = URL(fileURLWithPath: path)
        let stem = file.deletingPathExtension().lastPathComponent
        let ext = file.pathExtension.isEmpty ? "" : "." + file.pathExtension
        let place = folder.appendingPathComponent("From agents", isDirectory: true)
            .appendingPathComponent(safeName(sender.name), isDirectory: true)
        var number = 1
        while true {
            let url = place.appendingPathComponent((number == 1 ? stem : "\(stem) \(number)") + ext, isDirectory: false)
            if !taken(url) { return url }
            number += 1
        }
    }

    /// The extended attribute macOS keeps a download's origin in, which Finder's Get Info shows as Where from.
    public static let whereFroms = "com.apple.metadata:kMDItemWhereFroms"

    /// Writes a copy: the bytes, then where it came from (the original's path and the sender, as Where from), the
    /// sender as a Finder tag beside the tags it had, and last the original's date, which the read mark is judged
    /// by. All of it each time, since writing the bytes anew drops the attributes. Nothing goes in the name or the text.
    public static func writeCopy(_ data: Data, to copy: URL, original: String, sender: String, date: Date) throws {
        let fm = FileManager.default
        let kept = (try? URL(fileURLWithPath: copy.path).resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? []
        try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: copy, options: .atomic)
        let froms = try PropertyListSerialization.data(fromPropertyList: [original, sender], format: .binary, options: 0)
        let status = froms.withUnsafeBytes { setxattr(copy.path, whereFroms, $0.baseAddress, $0.count, 0, 0) }
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        try (URL(fileURLWithPath: copy.path) as NSURL).setResourceValue(kept.contains(sender) ? kept : kept + [sender], forKey: .tagNamesKey)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: copy.path)
    }

    /// The name Rename Tab gives an agent's file: none (its own again) when what's typed is empty or its own name.
    public static func shownName(typed: String, for path: String) -> String? {
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let file = URL(fileURLWithPath: path)
        return name.isEmpty || name == file.lastPathComponent || name == file.deletingPathExtension().lastPathComponent ? nil : name
    }

    /// A sender's name as a folder's: no slashes or colons, no leading dot, never empty.
    static func safeName(_ name: String) -> String {
        var safe = name.map { "/:\0".contains($0) ? "-" : String($0) }.joined().trimmingCharacters(in: .whitespaces)
        while safe.hasPrefix(".") { safe.removeFirst() }
        return safe.isEmpty ? "Agent" : safe
    }

    /// Folder Review's rule: read while the file has the date it had when it was marked. To the millisecond: a
    /// copy given its file's date reads it back up to half a microsecond off (APFS, 2026-12-17). A file gone with
    /// no copy (`stamp` nil) keeps its mark: a worktree deleted after its merge doesn't bring its dots back.
    public static func isRead(_ record: AgentRecord, stamp: Double?) -> Bool {
        guard let read = record.read else { return false }
        guard let stamp else { return true }
        return abs(read - stamp) < 0.001
    }

    /// The record with a file just arrived at its top. A file already there moves up and keeps its mark, copy and name.
    public static func adding(_ record: AgentRecord, to list: [AgentRecord], limit: Int = limit) -> [AgentRecord] {
        var record = record
        if let old = list.first(where: { $0.path == record.path }) {
            record.read = record.read ?? old.read
            record.copy = record.copy ?? old.copy
            record.name = record.name ?? old.name
            record.pane = record.pane ?? old.pane
            record.written = record.written ?? old.written
            record.saved = record.saved ?? old.saved
        }
        return Array(([record] + list.filter { $0.path != record.path }).prefix(limit))
    }

    /// The files by sender, newest first, the senders in the order of their newest file.
    public static func groups(_ list: [AgentRecord]) -> [(sender: AgentSender, files: [AgentRecord])] {
        var order: [String] = []
        var files: [String: [AgentRecord]] = [:]
        for record in list.sorted(by: { $0.opened > $1.opened }) {
            if files[record.sender.name] == nil { order.append(record.sender.name) }
            files[record.sender.name, default: []].append(record)
        }
        return order.map { (files[$0]![0].sender, files[$0]!) }
    }

    // MARK: Sending to an agent

    /// The text without its comments, as a short hash: what "edited" compares. A comment's markers, its lines and
    /// the `<span></span>` put before a marker that starts a line are left out, so adding comments is no edit.
    public static func fingerprint(_ text: String) -> String {
        let clean = MarkdownComments.strippingComments(from: text).replacingOccurrences(of: "<span></span>", with: "")
        return digest(clean)
    }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The record once Hashbrown has read its file from disk: unless the file has the date Hashbrown's own last
    /// save left, someone else (the agent) wrote it, and what it holds now is what "edited" is judged against.
    public static func seen(_ record: AgentRecord, stamp: Double?, text: String) -> AgentRecord {
        if let saved = record.saved, let stamp, abs(saved - stamp) < 0.001 { return record }
        var record = record
        record.written = fingerprint(text)
        return record
    }

    /// Whether the person changed the text in Hashbrown, apart from comments, since the agent last wrote it.
    public static func edited(_ record: AgentRecord, text: String) -> Bool {
        record.written.map { $0 != fingerprint(text) } ?? false
    }

    /// The comments in a file still open: with their words marked and their lines.
    public static func openComments(_ text: String) -> Int {
        MarkdownComments.comments(in: text).filter { $0.hasMarkers && $0.hasEntries }.count
    }

    /// The line submitted in the agent's pane, before how to answer it (`AgentChat.line`): what was left on the file and how to read it, then
    /// the person's own words. `name` is the agent's name for the file; `path` the file it can read. Nil when
    /// there's nothing to say. Never more than one line: a line break would submit what came before it.
    /// `command` is `hashbrown` as the agent's shell finds it.
    public static func sendLine(name: String, path: String, comments: Int, edited: Bool, note: String?, command: String = "hashbrown") -> String? {
        let note = note.map(oneLine).flatMap { $0.isEmpty ? nil : $0 }
        let name = oneLine(name)
        let read = "`\(command) comments \(shellQuoted(path)) --json`"
        let said: String?
        switch (comments, edited) {
        case (0, false): said = note == nil ? nil : "About \(name) in Hashbrown (\(shellQuoted(path))):"
        case (0, true): said = "I edited \(name) in Hashbrown. Re-read the file: \(shellQuoted(path))."
        case (1, _): said = "I left 1 comment on \(name)\(edited ? " and edited it" : "") in Hashbrown. Read it with \(read), reply with --reply, and re-read the file."
        default: said = "I left \(comments) comments on \(name)\(edited ? " and edited it" : "") in Hashbrown. Read them with \(read), reply on each with --reply, and re-read the file."
        }
        guard let said else { return nil }
        return oneLine([said, note].compactMap { $0 }.joined(separator: " "))
    }

    /// A path as the shell takes it: as it is when it has nothing the shell reads, else in single quotes.
    static func shellQuoted(_ path: String) -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_./-+@%,:=")
        guard !path.isEmpty, path.unicodeScalars.allSatisfy(plain.contains) else {
            return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        return path
    }

    /// Control characters (line breaks and tabs among them) as spaces, and the ends trimmed.
    static func oneLine(_ text: String) -> String {
        String(text.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : Character($0) })
            .trimmingCharacters(in: .whitespaces)
    }

    /// The folder Hashbrown keeps its own files in until another is chosen.
    public static func defaultFolder(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        home.appendingPathComponent("Documents/Hashbrown", isDirectory: true)
    }
}

extension String {
    fileprivate var nonEmpty: String? { isEmpty ? nil : self }
}
