import Foundation

/// What a Rex pane says about the agent in it, read from Rex's replies, for the chat: whether an agent runs
/// there now, whether it waits on a question, and whether its input box is empty. Rex has no method for the input
/// box, so it's read off the screen; when the screen doesn't say, the answer is nil and nothing is typed.
public enum AgentPane {
    /// The agent running in the pane, from `program_status` and `process`: a status record of an agent's app
    /// (OSC 7501) whose owner is the pane's foreground process, or else a foreground program named as an agent.
    /// A record alone isn't enough: `done` and `error` records outlive the program, and `idle` ones may.
    /// `blocked`: it waits on the person (a permission, a question), where typed words would answer it.
    public static func agent(status: Data, process: Data) -> (family: AgentFamily, blocked: Bool, state: String, pid: Int)? {
        let records = (json(status)?["records"] as? [[String: Any]]) ?? []
        guard let foreground = json(process)?["foreground"] as? [String: Any],
              let pid = (foreground["pid"] as? NSNumber)?.intValue, pid > 0 else { return nil }
        for record in records {
            guard let family = AgentFamily.named(in: record["app"] as? String),
                  let owner = (record["owner"] as? [String: Any])?["pid"] as? NSNumber, owner.intValue == pid else { continue }
            let state = record["state"] as? String ?? "idle"
            return (family, state == "blocked", state, pid)
        }
        // Grok's program is `agent-host-…`, run as `grok`.
        let names = ["argv0", "name", "invoked_path"].compactMap { foreground[$0] as? String }
        return names.lazy.compactMap { AgentFamily.program($0.hasPrefix("-") ? String($0.dropFirst()) : $0) }.first.map { ($0, false, "idle", pid) }
    }

    /// The sessions of `rex ls --json`.
    public static func sessions(_ listing: Data) -> [String] {
        (json(listing)?["sessions"] as? [[String: Any]] ?? []).compactMap { $0["session_id"] as? String }
    }

    /// The terminal panes of `rex block ls --json`, with their labels.
    public static func terminals(_ listing: Data) -> [(pane: String, label: String)] {
        (json(listing)?["blocks"] as? [[String: Any]] ?? []).compactMap { block in
            guard let pane = block["block_id"] as? String, (block["flavor"] as? String)?.hasPrefix("com.superlogical.terminal") == true else { return nil }
            return (pane, block["label"] as? String ?? "")
        }
    }

    /// The agent in a pane, for the list of them; nil when none runs there. Titles start with a spinner's frame in
    /// some agents, and say only the program's name in others.
    public static func listed(pane: String, label: String, status: Data, process: Data, title: Data) -> PaneAgent? {
        guard let agent = agent(status: status, process: process) else { return nil }
        let foreground = json(process)?["foreground"] as? [String: Any]
        let folder = foreground?["cwd"] as? String ?? ""
        let titled = String((json(title)?["title"] as? String ?? "").drop { blank($0) || "✳✻✽✶✢·*".contains($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let programs = [foreground?["name"] as? String, foreground?["argv0"] as? String].compactMap { $0?.lowercased() }
        let title = AgentFamily.program(titled) != nil || programs.contains(titled.lowercased()) || titled == "Claude Code" ? "" : titled
        let name = [title, label.lowercased() == "shell" ? "" : label, (folder as NSString).lastPathComponent].first { !$0.isEmpty }
        return PaneAgent(id: pane, name: name ?? agent.family.rawValue.capitalized, family: agent.family, state: agent.state, folder: folder, pid: agent.pid)
    }

    /// Whether the agent's input box is empty, from the live screen up to the cursor (`format`, text) and the live
    /// screen as escape sequences (`format`, vt): nil when the cursor isn't in an input box this knows.
    ///
    /// The agents' input boxes (Claude Code 2.1, Codex 0.178, Grok 2.0, 2026-12-17) put the terminal cursor at the
    /// caret, on a row that starts with a prompt (`❯`, `›`, `>`), inside a border (`│`) or not. What they show in
    /// an empty box is dim (SGR 2): "Try …", "Ask Codex to do anything". So the box is empty when every character
    /// of the caret's row after the prompt is a space, a border or dim, and the row under it is blank or the
    /// box's lower edge. Codex's theme sprinkles braille dots over its empty box; they count as spaces.
    public static func inputIsEmpty(upToCursor: String, screen: String) -> Bool? {
        let row = upToCursor.reduce(0) { $1 == "\n" ? $0 + 1 : $0 }
        let rows = screen.components(separatedBy: "\r\n")
        guard row < rows.count else { return nil }
        var shown = cells(rows[row]).filter { !$0.dim }.map(\.character)[...]
        while let first = shown.first, blank(first) || border(first) { shown.removeFirst() }
        guard let prompt = shown.first, "❯›>".contains(prompt) else { return nil }
        guard shown.dropFirst().allSatisfy({ blank($0) || border($0) }) else { return false }
        guard row + 1 < rows.count else { return true }
        let under = cells(rows[row + 1]).filter { !$0.dim }.map(\.character).drop { blank($0) || border($0) }
        guard let edge = under.first else { return true }
        return "─━╰└╚".contains(edge) ? true : false
    }

    static func blank(_ character: Character) -> Bool {
        character.isWhitespace || character.unicodeScalars.allSatisfy { (0x2800...0x28FF).contains($0.value) }
    }

    static func border(_ character: Character) -> Bool { "│┃|".contains(character) }

    /// One row of `format`'s escape sequences as its characters, each marked dim or not. SGR sets and clears dim
    /// (2 on; 0, 22 or nothing off; a colour's own numbers, `38;2;r;g;b`, aren't read as codes); a cursor move
    /// right (`CSI n C`) is that many spaces; any other sequence is skipped.
    static func cells(_ row: String) -> [(character: Character, dim: Bool)] {
        var found: [(Character, Bool)] = []
        var dim = false
        var scalars = row.unicodeScalars[...]
        var text = String.UnicodeScalarView()
        func flush() {
            for character in String(text) { found.append((character, dim)) }
            text = String.UnicodeScalarView()
        }
        while let scalar = scalars.popFirst() {
            guard scalar == "\u{1B}" else {
                if scalar.properties.generalCategory != .control { text.append(scalar) }
                continue
            }
            flush()
            guard let kind = scalars.popFirst() else { break }
            if kind == "]" {
                // OSC: up to BEL or ESC \.
                while let next = scalars.popFirst(), next != "\u{07}" {
                    if next == "\u{1B}" { _ = scalars.popFirst(); break }
                }
                continue
            }
            guard kind == "[" else { continue }
            var parameters = ""
            var final: Unicode.Scalar?
            while let next = scalars.popFirst() {
                if (0x40...0x7E).contains(next.value) { final = next; break }
                parameters.unicodeScalars.append(next)
            }
            let numbers = parameters.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) }
            if final == "m" {
                var index = 0
                while index < max(numbers.count, 1) {
                    let code = numbers.isEmpty ? 0 : numbers[index] ?? 0
                    switch code {
                    case 0, 22: dim = false
                    case 2: dim = true
                    // A colour: 38;5;n or 38;2;r;g;b (and 48, 58 for the background and underline).
                    case 38, 48, 58: index += index + 1 < numbers.count && numbers[index + 1] == 5 ? 2 : 4
                    default: break
                    }
                    index += 1
                }
            } else if final == "C" {
                for _ in 0..<max(numbers.first.flatMap { $0 } ?? 1, 1) { found.append((" ", dim)) }
            }
        }
        flush()
        return found
    }

    private static func json(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
