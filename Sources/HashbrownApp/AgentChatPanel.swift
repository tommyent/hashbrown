import AppKit
import SwiftUI

/// The chats about files with agents in Rex panes, for every window. What's typed here goes into the pane as one
/// line; the agent answers with `hashbrown chat <file> --reply`, which writes the answer beside it and says so
/// (`AgentChat.answered`).
@MainActor
final class AgentChats: ObservableObject {
    static let shared = AgentChats()
    static let readKey = "chatRead"

    /// Each chat read so far, by the path it's kept under.
    @Published private(set) var chats: [String: [ChatMessage]] = [:]
    /// The date of the last message seen in each chat.
    @Published private var read = UserDefaults.hashbrown.dictionary(forKey: AgentChats.readKey) as? [String: Double] ?? [:]
    /// What's typed and not sent about each file, for when its panel opens again.
    var drafts: [String: String] = [:]
    /// The path each file's chat is under, so a drawing doesn't ask the disk.
    private var paths: [URL: String] = [:]

    private init() {
        DistributedNotificationCenter.default().addObserver(forName: AgentChat.answered, object: nil, queue: .main) { [weak self] note in
            guard let path = note.object as? String else { return }
            MainActor.assumeIsolated { self?.reload(path) }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.chats.keys.forEach { self?.reload($0) } }
        }
    }

    private func reload(_ path: String) {
        let now = AgentChat.messages(path)
        if chats[path] != now { chats[path] = now }
    }

    /// The path a file's chat is under: an agent's file by its own path, also while its safety copy is on show.
    private func path(_ file: URL) -> String {
        if let known = paths[file] { return known }
        let path = AgentChat.path(FromAgents.shared.record(for: file).map { URL(fileURLWithPath: $0.path) } ?? file)
        paths[file] = path
        return path
    }

    /// Reads a file's chat from disk: its page opened.
    func load(_ file: URL) { reload(path(file)) }

    func messages(_ file: URL?) -> [ChatMessage] { file.flatMap { chats[path($0)] } ?? [] }

    func unread(_ file: URL?) -> Int {
        guard let file else { return 0 }
        let seen = read[path(file)] ?? 0
        return messages(file).filter { $0.sender != nil && $0.date > seen }.count
    }

    func markRead(_ file: URL) {
        guard unread(file) > 0, let last = messages(file).last else { return }
        read[path(file)] = last.date
        UserDefaults.hashbrown.set(read, forKey: Self.readKey)
    }

    /// A page's file has another name now.
    func moved(from old: URL, to new: URL) {
        let was = path(old)
        paths[new] = nil
        let now = path(new)
        AgentChat.move(from: was, to: now)
        if let seen = read[was] { read[now] = seen }
        reload(now)
    }

    /// The pane the chat goes to: the last message's, else the one the file came from.
    func pane(_ file: URL) -> String? {
        messages(file).last { $0.pane != nil }?.pane ?? FromAgents.shared.record(for: file)?.pane
    }

    /// `hashbrown` as an agent's shell finds it: by its name when the command on the shell's path is this app's.
    static var command: String { CommandLineTool.installed ? "hashbrown" : AgentFiles.shellQuoted(CommandLineTool.bundled.path) }

    /// The line for a file as its text stands. Comments and edits are named once: not again while the text is as it
    /// was at the last message.
    func line(_ file: URL, text: String, note: String) -> String? {
        let record = FromAgents.shared.record(for: file)
        let last = messages(file).last { $0.mark != nil }?.mark
        let news = last != AgentChat.mark(text)
        return AgentChat.line(name: URL(fileURLWithPath: record?.path ?? file.path).lastPathComponent,
                              path: record.flatMap(FromAgents.shared.shown)?.path ?? file.path, chat: path(file),
                              comments: news ? AgentFiles.openComments(text) : 0,
                              edited: news && record.map { AgentFiles.edited($0, text: text) } == true,
                              changed: news && last != nil,
                              // An agent's own file it knows; of any other, only that its text is new is known.
                              unread: news && record == nil, note: note, command: Self.command)
    }

    /// Saves the page, makes the line from the file as saved, and types it into the pane. Only a message that went is
    /// kept. Returns the line, to copy when it didn't.
    func send(_ note: String, about file: URL, document: NSDocument?, to recipient: PaneAgent) async -> (line: String?, sent: Rex.Sent) {
        if let document, document.isDocumentEdited, let url = document.fileURL, let type = document.fileType {
            let error: Error? = await withCheckedContinuation { done in
                document.save(to: url, ofType: type, for: .saveOperation) { done.resume(returning: $0) }
            }
            if let error { return (nil, .refused("The file couldn’t be saved: \(error.localizedDescription)")) }
        }
        let shown = FromAgents.shared.record(for: file).flatMap(FromAgents.shared.shown) ?? file
        guard let data = try? Data(contentsOf: shown) else { return (nil, .refused("This file isn’t on disk any more.")) }
        let text = FilePrep.decode(data)
        guard let line = line(file, text: text, note: note) else {
            return (nil, .refused("There’s nothing new to send: no comments, no edits, and no words of your own."))
        }
        let sent = await Rex.submit(line, to: recipient)
        guard sent == .sent else { return (line, sent) }
        let path = path(file)
        let words = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let asked = AgentFiles.openComments(text) == 0 && FromAgents.shared.record(for: file) == nil ? "Read this page." : "Read my comments and edits."
        do {
            try AgentChat.append(ChatMessage(text: words.isEmpty ? asked : words, pane: recipient.id, mark: AgentChat.mark(text)), to: path)
        } catch {
            return (nil, .refused("It was sent, but Hashbrown couldn’t keep the chat, so no answer can come here: \(error.localizedDescription)"))
        }
        reload(path)
        return (line, .sent)
    }
}

extension PageController {
    /// An HTML file's preview has no row for panels beside it; its source has.
    var canChat: Bool { fileURL != nil && (kind != .html || htmlSource) }

    func toggleChat() {
        guard showChat || canChat else { return }
        if !showChat {
            showSpellingReview = false
            if showHistory { toggleHistory() }
        }
        showChat.toggle()
    }
}

/// The chat about the page's file, at its right: which agent, what was said, and the box to write in.
struct AgentChatPanel: View {
    @ObservedObject var page: PageController
    let fileURL: URL?
    @ObservedObject private var chats = AgentChats.shared
    @State private var draft = ""
    @State private var pane: String?
    /// The agents in Rex's panes: nil until Rex has answered.
    @State private var agents: [PaneAgent]?
    @State private var unreachable = false
    @State private var state: String?
    /// It worked on the message and stopped, with no answer here.
    @State private var silent = false
    @State private var sending = false
    @State private var refusal: (why: String, line: String?)?
    @FocusState private var writing: Bool

    private var messages: [ChatMessage] { chats.messages(fileURL) }
    private var agent: PaneAgent? { agents?.first { $0.id == pane } }
    private var ink: Color { Color(nsColor: page.theme.ink) }
    private var primary: Color { Color(nsColor: page.theme.primary) }
    private var waiting: Bool { messages.last.map { $0.sender == nil } ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Chat").font(.title3.bold())
                Spacer()
                Button { page.toggleChat() } label: {
                    Label("Close Chat", systemImage: "xmark").labelStyle(.iconOnly)
                }.buttonStyle(.plain)
            }
            picker
            Divider()
            conversation
            composer
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .task(id: fileURL) { await open() }
        // Answers coming in while the panel is open are seen.
        .onChange(of: messages) { _, _ in if let fileURL { chats.markRead(fileURL) } }
        .task(id: "\(pane ?? "") \(messages.last?.id ?? "")") { await follow() }
        .onChange(of: draft) { _, draft in if let fileURL { chats.drafts[fileURL.path] = draft } }
    }

    private var picker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Menu {
                if let agents {
                    ForEach(ordered(agents)) { agent in
                        Button {
                            pane = agent.id
                            refusal = nil
                        } label: {
                            if let icon = AgentIcon.image(agent.family) { Image(nsImage: icon) }
                            Text(agent.name)
                            Text(detail(agent))
                        }
                    }
                    Divider()
                }
                Button("Refresh") { Task { await list() } }
            } label: {
                HStack(spacing: 6) {
                    if let agent { TabIcon(sender: AgentSender(name: agent.name, family: agent.family)) }
                    Text(agent?.name ?? (agents == nil ? "Looking for agents…" : "Choose an agent")).lineLimit(1).truncationMode(.tail)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                // The sidebar's selected row's colours. Circular: off-screen pictures draw a tick at each end of a
                // continuous capsule's outline.
                .background(Capsule(style: .circular).fill(primary.opacity(0.2)))
                .overlay(Capsule(style: .circular).strokeBorder(primary.opacity(0.4)))
                .contentShape(Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel("Agent")
            Text(status).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 12)
        }
    }

    private var status: String {
        if unreachable { return "Rex didn’t answer. Is it open?" }
        guard let agents else { return " " }
        if agents.isEmpty { return "No agent is running in Rex on this Mac." }
        guard let agent else { return pane == nil ? "Agents running in Rex on this Mac." : "The agent this chat was with isn’t running in its pane any more." }
        if silent { return "It finished without answering here. Look in its pane." }
        return PaneAgent.words(state ?? agent.state)
    }

    private func detail(_ agent: PaneAgent) -> String {
        [agent.family.rawValue.capitalized, (agent.folder as NSString).lastPathComponent, PaneAgent.words(agent.state)]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Those working in the file's folder first.
    private func ordered(_ agents: [PaneAgent]) -> [PaneAgent] {
        guard let path = fileURL?.path else { return agents }
        return agents.filter { $0.works(on: path) } + agents.filter { !$0.works(on: path) }
    }

    private var conversation: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if messages.isEmpty {
                    Text("Write to an agent about this page, or press Send to have it read the page, with your comments and edits. Its answers come here.")
                        .foregroundStyle(.secondary)
                }
                ForEach(messages) { row($0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.bottom)
        .frame(maxHeight: .infinity)
    }

    /// The person's words in a bubble at the right; an agent's as plain text, under its name: one chat may have
    /// answers from several.
    @ViewBuilder private func row(_ message: ChatMessage) -> some View {
        let date = Date(timeIntervalSince1970: message.date)
        let time = date.formatted(Calendar.current.isDateInToday(date) ? .dateTime.hour().minute() : .dateTime.month().day().hour().minute())
        let words = Text(Self.styled(message.text)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        if let sender = message.sender {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    TabIcon(sender: sender)
                    Text(sender.name).lineLimit(1).truncationMode(.middle)
                    Text(time)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                words
            }
        } else {
            words
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 18, style: .circular).fill(primary.opacity(0.18)))
                .help(time)
                .padding(.leading, 32)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }

    /// An answer's bold, code and links, its lines as written. A link goes only where a page's may.
    static func styled(_ text: String) -> AttributedString {
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .inlineOnlyPreservingWhitespace
        guard var styled = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        for run in styled.runs {
            if let link = run.link, link.scheme == nil || !HTMLSafe.allows(link.absoluteString, schemes: HTMLSafe.linkSchemes) { styled[run.range].link = nil }
        }
        return styled
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let refusal {
                Label(refusal.why, systemImage: "exclamationmark.triangle").font(.callout).fixedSize(horizontal: false, vertical: true)
                if let line = refusal.line {
                    Button("Copy Message") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(line, forType: .string)
                    }
                }
            }
            TextField("Message", text: $draft, prompt: Text("Message the agent…"), axis: .vertical)
                .lineLimit(1...8)
                .textFieldStyle(.plain)
                .focused($writing)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                // A pill at one line, and as round when it grows.
                .background(RoundedRectangle(cornerRadius: 18, style: .circular).fill(ink.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .circular)
                    .strokeBorder(writing ? Color(nsColor: page.theme.accent) : ink.opacity(0.18)))
                .contentShape(Rectangle())
                .onTapGesture { writing = true }
                .onSubmit { send() }
                // Shift-Return is a new line: by itself the field takes it for Return.
                .onKeyPress(keys: [.return], phases: .down) { press in
                    guard press.modifiers.contains(.shift), let editor = NSApp.currentEvent?.window?.firstResponder as? NSTextView else { return .ignored }
                    editor.insertNewlineIgnoringFieldEditor(nil)
                    return .handled
                }
            HStack {
                if sending { ProgressView().controlSize(.small) }
                Spacer()
                Button("Send") { send() }
                    .buttonStyle(FilledButton(theme: page.theme))
                    .disabled(agent == nil || sending)
                    .help("Save the page and tell the agent, with your new comments and edits")
            }
        }
    }

    private func open() async {
        guard let fileURL else { return }
        chats.load(fileURL)
        chats.markRead(fileURL)
        draft = chats.drafts[fileURL.path] ?? ""
        pane = chats.pane(fileURL)
        refusal = nil
        // Taking the keyboard selects what's in the box, and the next key would replace a draft.
        writing = draft.isEmpty
        await list()
    }

    private func list() async {
        let found = await Rex.agents()
        unreachable = found == nil
        agents = found ?? []
    }

    /// While a message waits for its answer, what the agent is doing, asked every three seconds.
    private func follow() async {
        silent = false
        state = nil
        guard let pane else { return }
        var worked = false
        repeat {
            state = await Rex.state(pane)
            if state == "working" { worked = true }
            silent = waiting && worked && (state == "idle" || state == "done")
            try? await Task.sleep(for: .seconds(3))
        } while waiting && !Task.isCancelled
    }

    private func send() {
        guard let fileURL, let agent, !sending else { return }
        let note = draft
        let document = page.windowDocument
        sending = true
        refusal = nil
        Task {
            let result = await chats.send(note, about: fileURL, document: document, to: agent)
            sending = false
            switch result.sent {
            case .sent:
                if draft == note { draft = "" }
            case .refused(let why): refusal = (why, result.line)
            }
        }
    }
}
