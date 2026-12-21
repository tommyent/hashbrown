import Foundation

/// One message of a chat about a file.
public struct ChatMessage: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    /// In seconds since 1970.
    public var date: Double
    /// The agent that wrote it; nil for the person.
    public var sender: AgentSender?
    public var text: String
    /// Of the person's: the Rex pane it was typed into, and the file's text as it was then (`AgentChat.mark`).
    public var pane: String?
    public var mark: String?

    public init(id: String = UUID().uuidString, date: Double = Date().timeIntervalSince1970, sender: AgentSender? = nil,
                text: String, pane: String? = nil, mark: String? = nil) {
        self.id = id
        self.date = date
        self.sender = sender
        self.text = text
        self.pane = pane
        self.mark = mark
    }
}

/// The chat about a file with an agent in a Rex pane. The person's messages are typed into the pane; the agent
/// answers with `hashbrown chat <file> --reply`, which any agent can run. Both are kept as lines of JSON, a file for
/// each document, in Application Support and never in the document: a chat is nothing to commit.
public enum AgentChat {
    /// Posted between processes once `hashbrown chat --reply` has written an answer, with the file's path (`path`).
    public static let answered = Notification.Name(AppIdentity.bundle + ".chat")

    /// What a file's chat is kept under: where the file really is. One that's gone keeps its chat: its folder, or
    /// the nearest one left, is still named as it really is.
    public static func path(_ file: URL) -> String {
        var at = file.standardizedFileURL
        var gone: [String] = []
        while !FileManager.default.fileExists(atPath: at.path), at.path != "/" {
            gone.insert(at.lastPathComponent, at: 0)
            at.deleteLastPathComponent()
        }
        return gone.reduce(FolderScan.real(at)) { ($0 as NSString).appendingPathComponent($1) }
    }

    static func store(_ path: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/\(AppIdentity.bundle)/Chats", isDirectory: true)
            .appendingPathComponent(AgentFiles.digest(path) + ".jsonl", isDirectory: false)
    }

    /// The chat about the file at `path`, oldest first. A line that can't be read is passed over.
    public static func messages(_ path: String) -> [ChatMessage] {
        guard let data = try? Data(contentsOf: store(path)) else { return [] }
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? JSONDecoder().decode(ChatMessage.self, from: $0) }
    }

    /// Adds a message as one write at the file's end, so the app and an agent writing at once both keep theirs.
    public static func append(_ message: ChatMessage, to path: String) throws {
        let store = store(path)
        try FileManager.default.createDirectory(at: store.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let line = try JSONEncoder().encode(message) + Data("\n".utf8)
        let file = open(store.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard file >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(file) }
        guard line.withUnsafeBytes({ write(file, $0.baseAddress, $0.count) }) == line.count else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// The chat goes with a file that got another name, unless that one has a chat of its own. The new name is left
    /// at the old one: the agent still answers there (`current`).
    public static func move(from old: String, to new: String) {
        guard old != new, (try? FileManager.default.moveItem(at: store(old), to: store(new))) != nil else { return }
        try? Data(new.utf8).write(to: moved(old))
    }

    private static func moved(_ path: String) -> URL { store(path).deletingPathExtension().appendingPathExtension("moved") }

    /// Where the chat asked for under `path` is now: under the file's new name when it was renamed.
    /// shortcut: once another file has the old name and a chat of its own, a late answer goes to that one; an id in
    /// the answer's command would tell them apart.
    public static func current(_ path: String) -> String {
        var at = path
        var seen: Set<String> = []
        while !FileManager.default.fileExists(atPath: store(at).path) {
            guard seen.insert(at).inserted, let next = try? String(contentsOf: moved(at), encoding: .utf8) else { return path }
            at = next
        }
        return at
    }

    /// A file's text, comments and all, as a short hash: whether anything is new since the last message.
    public static func mark(_ text: String) -> String { AgentFiles.digest(text) }

    /// The one line typed into the agent's pane: what's new on the file and the person's words
    /// (`AgentFiles.sendLine`), then how to answer. `path` is the file the agent can read, `chat` the one the chat is
    /// kept under, `changed` that the text isn't what it was at the last message, `unread` that the agent hasn't been
    /// told of the text as it is: with nothing else to say, it's asked to read it. `command` is `hashbrown` as the
    /// agent's shell finds it. Nil when there's nothing to say.
    public static func line(name: String, path: String, chat: String, comments: Int, edited: Bool, changed: Bool,
                            unread: Bool = false, note: String, command: String) -> String? {
        guard let said = AgentFiles.sendLine(name: name, path: path, comments: comments, edited: edited, note: note, command: command)
                ?? (unread ? AgentFiles.oneLine("Please read \(name): \(AgentFiles.shellQuoted(path)).") : nil) else { return nil }
        // Said by the other two already. Who changed it isn't known here: it may have been the agent.
        let reread = changed && comments == 0 && !edited ? " The file changed since my last message, so re-read it." : ""
        return said + reread + " (I'm reading in Hashbrown, not here. Answer with: \(command) chat \(AgentFiles.shellQuoted(chat)) --reply '<your answer>')"
    }
}

/// An agent running in a Rex pane, as the chat's list of them shows it.
public struct PaneAgent: Equatable, Identifiable, Sendable {
    /// The pane (`block:…`).
    public var id: String
    /// What a person calls it: the pane's title, else its label, else the folder it works in, else the agent's own name.
    public var name: String
    public var family: AgentFamily
    public var state: String
    public var folder: String
    /// The foreground process when Rex listed this agent. A pane can host a different agent later.
    public let pid: Int

    public init(id: String, name: String, family: AgentFamily, state: String, folder: String, pid: Int) {
        self.id = id
        self.name = name
        self.family = family
        self.state = state
        self.folder = folder
        self.pid = pid
    }

    /// Whether the agent works in the file's folder or one above it: those are listed first.
    public func works(on path: String) -> Bool { !folder.isEmpty && folder != "/" && path.hasPrefix(folder + "/") }

    /// Its state in a few words.
    public static func words(_ state: String) -> String {
        switch state {
        case "working": "Working"
        case "blocked": "Waiting for you in Rex"
        case "error": "Stopped with an error"
        default: "Ready"
        }
    }
}
