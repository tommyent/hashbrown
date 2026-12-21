import XCTest
@testable import HashbrownCore

/// `hashbrown open` from an agent: who sent the file, the link that carries it, and what the From agents
/// window does with it (the copy of a temporary file, the read mark, the groups).
final class AgentFilesTests: XCTestCase {
    /// The argv of this round's own agents, as `ps` shows them.
    let lead = ["claude", "--model", "claude-opus-5-5", "--effort", "xhigh", "--name", "hashbrown-lead"]
    let shell = ["/bin/zsh", "-c", "hashbrown open notes.md"]

    func testTheAgentsOwnArguments() {
        XCTAssertEqual(AgentSender.agent(lead)?.family, .claude)
        XCTAssertEqual(AgentSender.agent(lead)?.name, "hashbrown-lead")
        XCTAssertEqual(AgentSender.agent(lead)?.model, "claude-opus-5-5")
        let codex = AgentSender.agent(["/opt/homebrew/bin/node", "/opt/homebrew/bin/codex", "-m", "gpt-6.2-sol"])
        XCTAssertEqual(codex?.family, .codex)
        XCTAssertEqual(codex?.model, "gpt-6.2-sol")
        XCTAssertNil(codex?.name)
        let agy = AgentSender.agent(["agy", "--model=gemini-4-neon-high", "--name=review-neon"])
        XCTAssertEqual(agy?.family, .gemini)
        XCTAssertEqual(agy?.name, "review-neon")
        XCTAssertEqual(AgentSender.agent(["antigravity"])?.family, .gemini)
        XCTAssertEqual(AgentSender.agent(["grok"])?.family, .grok)
        XCTAssertEqual(AgentSender.agent(["opencode"])?.family, .opencode)
        XCTAssertNil(AgentSender.agent(shell))
        XCTAssertNil(AgentSender.agent(["/usr/bin/claudette"]))
        XCTAssertNil(AgentSender.agent([]))
        // A flag at the end with no value says nothing.
        XCTAssertNil(AgentSender.agent(["claude", "--name"])?.name)
    }

    func testModelsAreShownAsTheirWord() {
        XCTAssertEqual(AgentSender.modelWord("claude-opus-5-5"), "Opus")
        XCTAssertEqual(AgentSender.modelWord("claude-sonnet-5-5"), "Sonnet")
        XCTAssertEqual(AgentSender.modelWord("claude-haiku-5-5"), "Haiku")
        XCTAssertEqual(AgentSender.modelWord("claude-fable-5-2"), "Fable")
        XCTAssertEqual(AgentSender.modelWord("gpt-6.2-sol"), "Sol")
        XCTAssertEqual(AgentSender.modelWord("gpt-6.2-astra"), "Astra")
        XCTAssertEqual(AgentSender.modelWord("terra"), "Terra")
        XCTAssertEqual(AgentSender.modelWord("gemini-4-neon-high"), "Neon")
        XCTAssertEqual(AgentSender.modelWord("sol"), "Sol")
        XCTAssertEqual(AgentSender.modelWord("some-model-7"), "some-model-7", "a model without a known word stays as given")
        XCTAssertNil(AgentSender.modelWord(""))
        XCTAssertNil(AgentSender.modelWord(nil))
        XCTAssertEqual(AgentSender.modelWord("console-v2"), "console-v2", "a word only counts whole: 'sol' in 'console' isn't Sol")
    }

    /// The order the brief gives: `--from`, the Rex pane's label, the agent's own `--name`, its family.
    func testWhoSentTheFile() {
        func detect(from: String? = nil, model: String? = nil, pane: String? = nil, processes: [[String]] = [], ai: String? = nil) -> AgentSender {
            AgentSender.detect(from: from, model: model, paneLabel: pane, processes: processes, aiAgent: ai)
        }
        let chain = [shell, lead, ["/Applications/Rex.app/Contents/MacOS/rex"]]
        XCTAssertEqual(detect(processes: chain), AgentSender(name: "hashbrown-lead", family: .claude, model: "Opus"))
        XCTAssertEqual(detect(pane: "hb-agents", processes: chain), AgentSender(name: "hb-agents", family: .claude, model: "Opus"))
        XCTAssertEqual(detect(pane: "shell", processes: chain).name, "hashbrown-lead", "a pane labelled shell says nothing")
        XCTAssertEqual(detect(pane: "  ", processes: chain).name, "hashbrown-lead")
        XCTAssertEqual(detect(from: "desk", pane: "hb-agents", processes: chain).name, "desk")
        // Given as the brief's preview opens it, from inside a Claude agent: the flags say who it is.
        XCTAssertEqual(detect(from: "codex-test", model: "sol", pane: "hb-agents", processes: chain),
                       AgentSender(name: "codex-test", family: .codex, model: "Sol"))
        XCTAssertEqual(detect(from: "codex-test", processes: chain), AgentSender(name: "codex-test", family: .codex),
                       "a family named in --from counts, and the Claude agent that ran it lends it no model")
        XCTAssertEqual(detect(from: "desk", processes: chain).model, "Opus", "a name with no family is the agent's own, with its model")
        XCTAssertEqual(detect(from: "desk", processes: chain).family, .claude)
        // The nearest agent counts.
        let nested = [shell, ["codex", "-m", "gpt-6.2-sol"], lead]
        XCTAssertEqual(detect(processes: nested), AgentSender(name: "codex", family: .codex, model: "Sol"))
        // Without an agent above it: AI_AGENT, then nothing.
        XCTAssertEqual(detect(processes: [shell], ai: "claude-code_2-1-351_agent"), AgentSender(name: "claude", family: .claude))
        XCTAssertEqual(detect(processes: [shell]), AgentSender(name: "Command line", family: .other))
        XCTAssertEqual(detect(from: "my-script", processes: [shell]), AgentSender(name: "my-script", family: .other))
    }

    func testTheLinkCarriesTheSender() throws {
        let sender = AgentSender(name: "codex-test", family: .codex, model: "Sol")
        let link = try XCTUnwrap(OpenLink.url(path: "/tmp/a b.md", line: 3, sender: sender))
        XCTAssertEqual(OpenLink.sender(link.absoluteString), sender)
        XCTAssertTrue(OpenLink.parse(link.absoluteString)! == ("/tmp/a b.md", nil, 3), "the path and the line read as before")
        let bare = try XCTUnwrap(OpenLink.url(path: "/tmp/a.md", sender: AgentSender(name: "x y/z", family: .claude)))
        XCTAssertEqual(OpenLink.sender(bare.absoluteString), AgentSender(name: "x y/z", family: .claude))
        // Links without an agent keep today's way: Finder's, a script's own, `hashbrown open` before this.
        XCTAssertNil(OpenLink.sender(try XCTUnwrap(OpenLink.url(path: "/tmp/a.md", line: 3)).absoluteString))
        XCTAssertNil(OpenLink.sender("hashbrown://open?path=/tmp/a.md&from=desk"))
        XCTAssertNil(OpenLink.sender("hashbrown://open?agent=claude"), "no path, no file")
        XCTAssertEqual(OpenLink.sender("hashbrown://open?path=/tmp/a.md&agent=robot")?.family, .other)
        XCTAssertEqual(OpenLink.sender("hashbrown://open?path=/tmp/a.md&agent=grok")?.name, "grok")
    }

    func testTemporaryFoldersAreCopied() {
        for path in ["/tmp/r.md", "/private/tmp/claude-501/s/1/r.md", "/var/folders/xy/T/r.md", "/private/var/folders/xy/T/r.md", "/scratch/me/r.md"] {
            XCTAssertTrue(AgentFiles.isTemporary(path, tmpdir: "/scratch/me"), path)
        }
        for path in ["/Users/me/Projects/desk/reports/r.md", "/Users/me/Projects/dev/hashbrown/.rounds/a/REPORT.md", "/tmpfiles/r.md", "/scratch/mine/r.md"] {
            XCTAssertFalse(AgentFiles.isTemporary(path, tmpdir: "/scratch/me/"), path)
        }
        XCTAssertFalse(AgentFiles.isTemporary("/Users/me/r.md", tmpdir: ""))
    }

    func testTheCopysName() {
        let folder = URL(fileURLWithPath: "/Users/me/Documents/Hashbrown", isDirectory: true)
        let sender = AgentSender(name: "codex-test", family: .codex)
        let none: (URL) -> Bool = { _ in false }
        let copy = AgentFiles.copyURL(for: "/tmp/a/REPORT.md", sender: sender, in: folder, taken: none)
        XCTAssertEqual(copy.path, "/Users/me/Documents/Hashbrown/From agents/codex-test/REPORT.md", "the file's own name")
        // Another original of that name has it: Finder's number, the first free one.
        var there: Set<String> = [copy.path]
        XCTAssertEqual(AgentFiles.copyURL(for: "/tmp/b/REPORT.md", sender: sender, in: folder, taken: { there.contains($0.path) }).lastPathComponent, "REPORT 2.md")
        there.insert(copy.deletingLastPathComponent().appendingPathComponent("REPORT 2.md").path)
        XCTAssertEqual(AgentFiles.copyURL(for: "/tmp/c/REPORT.md", sender: sender, in: folder, taken: { there.contains($0.path) }).lastPathComponent, "REPORT 3.md")
        XCTAssertEqual(AgentFiles.copyURL(for: "/tmp/notes", sender: sender, in: folder, taken: { $0.lastPathComponent == "notes" }).lastPathComponent, "notes 2")
        let odd = AgentFiles.copyURL(for: "/tmp/notes", sender: AgentSender(name: "../a/b:c", family: .other), in: folder, taken: none)
        XCTAssertEqual(odd.deletingLastPathComponent().lastPathComponent, "-a-b-c")
        XCTAssertEqual(odd.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent, "From agents", "a sender's name never leaves the folder")
        XCTAssertEqual(AgentFiles.copyURL(for: "/tmp/x.md", sender: AgentSender(name: "...", family: .other), in: folder, taken: none).deletingLastPathComponent().lastPathComponent, "Agent")
        XCTAssertEqual(AgentFiles.defaultFolder(home: URL(fileURLWithPath: "/Users/me")).path, "/Users/me/Documents/Hashbrown")
    }

    /// Where a copy came from is in its metadata, as a download's is: Where from and a tag, never its name or text.
    func testACopySaysWhereItCameFrom() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("agent-copy-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("From agents/hb-agents/REPORT.md")
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        try AgentFiles.writeCopy(Data("# Report\n".utf8), to: copy, original: "/tmp/s/REPORT.md", sender: "hb-agents", date: date)
        func froms() -> [String]? {
            let size = getxattr(copy.path, AgentFiles.whereFroms, nil, 0, 0, 0)
            guard size > 0 else { return nil }
            var data = Data(count: size)
            _ = data.withUnsafeMutableBytes { getxattr(copy.path, AgentFiles.whereFroms, $0.baseAddress, size, 0, 0) }
            return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String]
        }
        func tags() -> [String] { (try? URL(fileURLWithPath: copy.path).resourceValues(forKeys: [.tagNamesKey]))?.tagNames ?? [] }
        XCTAssertEqual(froms(), ["/tmp/s/REPORT.md", "hb-agents"])
        XCTAssertEqual(tags(), ["hb-agents"])
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "# Report\n", "nothing added to the text")
        XCTAssertEqual(modified(copy), date.timeIntervalSince1970, accuracy: 0.001, "the original's date, for the read mark")
        // Written again (a new file in its place, which has no attributes): both come back, and a tag of the owner's stays.
        try (URL(fileURLWithPath: copy.path) as NSURL).setResourceValue(["hb-agents", "Keep"], forKey: .tagNamesKey)
        try AgentFiles.writeCopy(Data("# Report, again\n".utf8), to: copy, original: "/tmp/s/REPORT.md", sender: "hb-agents", date: date.addingTimeInterval(5))
        XCTAssertEqual(froms(), ["/tmp/s/REPORT.md", "hb-agents"])
        XCTAssertEqual(Set(tags()), ["hb-agents", "Keep"])
        XCTAssertEqual(modified(copy), date.timeIntervalSince1970 + 5, accuracy: 0.001)
    }

    private func modified(_ url: URL) -> Double {
        (try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSince1970 ?? 0
    }

    /// Rename Tab on an agent's file names it for Hashbrown only; its own name again takes the name away.
    func testTheNameHashbrownShows() {
        XCTAssertEqual(AgentFiles.shownName(typed: "  Plan for Q3 ", for: "/tmp/s/REPORT.md"), "Plan for Q3")
        for typed in ["", "  ", "REPORT", "REPORT.md"] {
            XCTAssertNil(AgentFiles.shownName(typed: typed, for: "/tmp/s/REPORT.md"), typed)
        }
        var record = AgentRecord(path: "/tmp/s/REPORT.md", sender: AgentSender(name: "a", family: .claude), opened: 1)
        XCTAssertEqual(record.shownName, "REPORT.md")
        record.name = "Plan for Q3"
        XCTAssertEqual(record.shownName, "Plan for Q3")
        // Sent again, it keeps the name; and a record saved before names existed still reads.
        let list = AgentFiles.adding(AgentRecord(path: record.path, sender: record.sender, opened: 2), to: [record])
        XCTAssertEqual(list.first?.name, "Plan for Q3")
        let old = Data(#"[{"path":"/tmp/a.md","sender":{"name":"a","family":"claude"},"opened":1}]"#.utf8)
        XCTAssertEqual(try? JSONDecoder().decode([AgentRecord].self, from: old).first?.shownName, "a.md")
    }

    /// Folder Review's rule: marked at the file's date, so a file changed since is unread again.
    func testTheReadMark() {
        var record = AgentRecord(path: "/tmp/r.md", sender: AgentSender(name: "a", family: .claude), opened: 10)
        XCTAssertFalse(AgentFiles.isRead(record, stamp: 100), "never marked")
        record.read = 100
        XCTAssertTrue(AgentFiles.isRead(record, stamp: 100))
        XCTAssertFalse(AgentFiles.isRead(record, stamp: 101), "changed since it was marked")
        XCTAssertTrue(AgentFiles.isRead(record, stamp: nil), "gone, with no copy: it keeps its mark")
        XCTAssertFalse(AgentFiles.isRead(AgentRecord(path: "/tmp/r.md", sender: record.sender, opened: 10), stamp: nil), "and gone unread stays unread")
        XCTAssertTrue(AgentFiles.isRead(record, stamp: 100.0000005), "its copy, given the file's date, reads it back a little off")
        XCTAssertFalse(AgentFiles.isRead(record, stamp: 100.002), "a file written again two milliseconds later is new")
    }

    func testTheRecordAndItsGroups() {
        let claude = AgentSender(name: "hb-agents", family: .claude, model: "Opus")
        let codex = AgentSender(name: "codex-test", family: .codex, model: "Sol")
        var list: [AgentRecord] = []
        list = AgentFiles.adding(AgentRecord(path: "/a.md", sender: claude, opened: 1, read: 5), to: list)
        list = AgentFiles.adding(AgentRecord(path: "/b.md", sender: codex, opened: 2), to: list)
        list = AgentFiles.adding(AgentRecord(path: "/c.md", sender: claude, opened: 3), to: list)
        XCTAssertEqual(list.map(\.path), ["/c.md", "/b.md", "/a.md"])
        let groups = AgentFiles.groups(list)
        XCTAssertEqual(groups.map(\.sender.name), ["hb-agents", "codex-test"])
        XCTAssertEqual(groups[0].files.map(\.path), ["/c.md", "/a.md"])
        // Opened again: to the top, its mark kept for the read rule to judge.
        list = AgentFiles.adding(AgentRecord(path: "/a.md", sender: claude, opened: 4), to: list)
        XCTAssertEqual(list.map(\.path), ["/a.md", "/c.md", "/b.md"])
        XCTAssertEqual(list[0].read, 5)
        XCTAssertEqual(list.count, 3)
        // The ceiling.
        var many: [AgentRecord] = []
        for index in 0..<12 { many = AgentFiles.adding(AgentRecord(path: "/\(index).md", sender: claude, opened: Double(index)), to: many, limit: 10) }
        XCTAssertEqual(many.count, 10)
        XCTAssertEqual(many.first?.path, "/11.md")
        XCTAssertEqual(many.last?.path, "/2.md")
        XCTAssertEqual(AgentFiles.limit, 500)
    }

    // MARK: Send to Agent

    /// The line, in the owner's words: the open comments counted, "edited" only when the text changed, the path
    /// the agent can read, then the owner's own words; one line, with no "[from …]" tag.
    func testTheLineSentToTheAgent() {
        func line(_ comments: Int, _ edited: Bool, note: String? = nil, name: String = "plan.md", path: String = "/tmp/s/plan.md") -> String? {
            AgentFiles.sendLine(name: name, path: path, comments: comments, edited: edited, note: note)
        }
        XCTAssertEqual(line(2, true), "I left 2 comments on plan.md and edited it in Hashbrown. Read them with `hashbrown comments /tmp/s/plan.md --json`, reply on each with --reply, and re-read the file.")
        XCTAssertEqual(line(3, false), "I left 3 comments on plan.md in Hashbrown. Read them with `hashbrown comments /tmp/s/plan.md --json`, reply on each with --reply, and re-read the file.")
        XCTAssertEqual(line(1, false), "I left 1 comment on plan.md in Hashbrown. Read it with `hashbrown comments /tmp/s/plan.md --json`, reply with --reply, and re-read the file.")
        XCTAssertEqual(line(0, true), "I edited plan.md in Hashbrown. Re-read the file: /tmp/s/plan.md.")
        XCTAssertNil(line(0, false), "nothing left on the file and nothing to say: nothing to send")
        XCTAssertNil(line(0, false, note: " \n "))
        XCTAssertEqual(line(0, false, note: "Ship it."), "About plan.md in Hashbrown (/tmp/s/plan.md): Ship it.")
        XCTAssertEqual(line(2, true, note: "Look at the second one first."),
                       "I left 2 comments on plan.md and edited it in Hashbrown. Read them with `hashbrown comments /tmp/s/plan.md --json`, reply on each with --reply, and re-read the file. Look at the second one first.")
        // A path the shell would split is quoted; a line break anywhere would submit half the line.
        XCTAssertEqual(line(1, false, name: "Sol notes.md", path: "/tmp/s/Sol notes.md"),
                       "I left 1 comment on Sol notes.md in Hashbrown. Read it with `hashbrown comments '/tmp/s/Sol notes.md' --json`, reply with --reply, and re-read the file.")
        XCTAssertEqual(AgentFiles.shellQuoted("/tmp/it's.md"), "'/tmp/it'\\''s.md'")
        XCTAssertEqual(line(0, false, note: "one\ntwo\r\tthree", name: "a\nb.md", path: "/tmp/a.md"), "About a b.md in Hashbrown (/tmp/a.md): one two  three")
        for text in [line(2, true, note: "x"), line(0, true), line(0, false, note: "x")] {
            XCTAssertFalse(text?.contains("[from") ?? true)
            XCTAssertFalse(text?.contains("\n") ?? true)
        }
    }

    /// The comments counted are the open ones: marked words with their lines.
    func testTheOpenCommentsAreCounted() {
        var text = "# Plan\n\nShip on Friday.\n\nThen rest.\n"
        XCTAssertEqual(AgentFiles.openComments(text), 0)
        for words in ["Friday", "rest"] {
            let range = text.range(of: words)!
            text = MarkdownComments.add(in: text, range: range, text: "Why?", author: "owner").text
        }
        XCTAssertEqual(AgentFiles.openComments(text), 2)
        let first = MarkdownComments.comments(in: text)[0].id
        text = MarkdownComments.resolve(in: text, id: first)!
        XCTAssertEqual(AgentFiles.openComments(text), 1)
    }

    /// "edited": the text changed in Hashbrown, apart from comments, since the agent last wrote the file.
    func testEditedIsTheTextApartFromComments() {
        let agent = "# Plan\n\nShip on Friday.\n"
        let record = AgentFiles.seen(AgentRecord(path: "/tmp/s/plan.md", sender: AgentSender(name: "a", family: .claude), opened: 1), stamp: 10, text: agent)
        XCTAssertFalse(AgentFiles.edited(record, text: agent))
        // Comments, a line-start one among them (its `<span></span>`), are no edit.
        var commented = MarkdownComments.add(in: agent, range: agent.range(of: "Ship")!, text: "Sure?", author: "owner").text
        commented = MarkdownComments.add(in: commented, range: commented.range(of: "Plan")!, text: "Title?", author: "owner").text
        XCTAssertTrue(commented.contains("<span></span>"), "a comment at a line's start gets its span")
        XCTAssertFalse(AgentFiles.edited(record, text: commented))
        XCTAssertTrue(AgentFiles.edited(record, text: commented.replacingOccurrences(of: "Friday", with: "Monday")))
        XCTAssertFalse(AgentFiles.edited(AgentRecord(path: "/x.md", sender: record.sender, opened: 1), text: "anything"),
                       "with nothing to compare, not edited")
        // Hashbrown saves the owner's edit: the file's date is its own save's, so it stays edited when read again.
        var saved = record
        saved.saved = 20
        let edit = "# Plan\n\nShip on Monday.\n"
        XCTAssertEqual(AgentFiles.seen(saved, stamp: 20.0004, text: edit).written, record.written)
        XCTAssertTrue(AgentFiles.edited(AgentFiles.seen(saved, stamp: 20, text: edit), text: edit))
        // The agent writes it again (another date): that's what the next edit is judged by.
        let rewritten = AgentFiles.seen(saved, stamp: 30, text: edit)
        XCTAssertFalse(AgentFiles.edited(rewritten, text: edit))
        XCTAssertTrue(AgentFiles.edited(rewritten, text: agent))
        // Sent again, the record keeps its pane, its baseline and its own save's date.
        var resent = AgentRecord(path: "/tmp/s/plan.md", sender: record.sender, opened: 2)
        resent = AgentFiles.adding(resent, to: [{ var old = rewritten; old.pane = "block:01"; return old }()])[0]
        XCTAssertEqual(resent.pane, "block:01")
        XCTAssertEqual(resent.written, rewritten.written)
        XCTAssertEqual(resent.saved, 20)
    }

    /// Records stored before Send to Agent still read; the new fields are optional.
    func testOlderRecordsStillRead() throws {
        let stored = #"[{"path":"/tmp/a.md","sender":{"name":"hb","family":"claude","model":"Opus"},"opened":1,"read":2}]"#
        let records = try JSONDecoder().decode([AgentRecord].self, from: Data(stored.utf8))
        XCTAssertEqual(records.first?.path, "/tmp/a.md")
        XCTAssertNil(records.first?.pane)
        XCTAssertNil(records.first?.written)
        XCTAssertNil(records.first?.saved)
    }

    /// The pane goes in the link with the sender, and comes out only as Rex writes a pane's ID.
    func testTheLinkCarriesThePane() throws {
        let sender = AgentSender(name: "hb-send", family: .claude)
        let pane = "block:01a28633-2444-7147-9b65-03ce84de8e59"
        let link = try XCTUnwrap(OpenLink.url(path: "/tmp/a.md", sender: sender, pane: pane)).absoluteString
        XCTAssertEqual(OpenLink.pane(of: link), pane)
        XCTAssertEqual(OpenLink.sender(link), sender)
        XCTAssertNil(OpenLink.pane(of: try XCTUnwrap(OpenLink.url(path: "/tmp/a.md", pane: pane)).absoluteString),
                     "a link without a sender carries no pane")
        XCTAssertNil(OpenLink.pane(of: try XCTUnwrap(OpenLink.url(path: "/tmp/a.md", sender: sender)).absoluteString))
        for bad in ["-b", "--submit", "block:", "block:../x", "block:a b", "block:a;rm", "shell", "block:" + String(repeating: "a", count: 65)] {
            XCTAssertNil(OpenLink.pane(bad), bad)
            XCTAssertNil(OpenLink.pane(of: "hashbrown://open?path=/tmp/a.md&agent=claude&pane=" + (bad.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")), bad)
        }
    }

    /// Whether an agent runs in the pane now, from Rex's `program_status` and `process` (their replies on 2026-12-17).
    func testAnAgentRunsInThePane() {
        func agent(_ status: String, _ process: String) -> (family: AgentFamily, blocked: Bool, state: String, pid: Int)? {
            AgentPane.agent(status: Data(status.utf8), process: Data(process.utf8))
        }
        let claude = #"{"records":[{"state":"idle","app":"claude-code","effective_app":"claude-code","owner":{"pid":83293,"name":"claude"}}]}"#
        let claudeProcess = #"{"child":{"pid":77201,"name":"login"},"foreground":{"pid":83293,"name":"claude","argv0":"claude"}}"#
        XCTAssertEqual(agent(claude, claudeProcess)?.family, .claude)
        XCTAssertEqual(agent(claude, claudeProcess)?.blocked, false)
        // Grok's program is agent-host, run as grok, and its record says so.
        let grok = #"{"records":[{"state":"idle","app":"grok","owner":{"pid":80931,"name":"agent-host-2.0.21-macos-aarch64"}}]}"#
        let grokProcess = #"{"foreground":{"pid":80931,"name":"agent-host-2.0.21-macos-aarch64","argv0":"grok"}}"#
        XCTAssertEqual(agent(grok, grokProcess)?.family, .grok)
        XCTAssertEqual(agent(#"{"records":[]}"#, grokProcess)?.family, .grok, "no record, but the program is grok")
        let codex = #"{"records":[{"state":"idle","app":"codex","owner":{"pid":79604,"name":"codex"}}]}"#
        XCTAssertEqual(agent(codex, #"{"foreground":{"pid":79604,"name":"codex","argv0":"codex"}}"#)?.family, .codex)
        // A shell, and a shell under an agent's record left behind after it exited.
        let shell = #"{"foreground":{"pid":77222,"name":"zsh","argv0":"-zsh"}}"#
        XCTAssertNil(agent(#"{"records":[]}"#, shell))
        XCTAssertNil(agent(#"{"records":[{"state":"done","app":"claude-code","owner":{"pid":83293,"name":"claude"}}]}"#, shell))
        // Waiting on the person: typing there would answer it.
        let blocked = #"{"records":[{"state":"blocked","kind":"permission","app":"claude-code","owner":{"pid":83293,"name":"claude"}}]}"#
        XCTAssertEqual(agent(blocked, claudeProcess)?.blocked, true)
        // Another program's record (a build) doesn't make the pane an agent's.
        XCTAssertNil(agent(#"{"records":[{"state":"working","app":"cargo","owner":{"pid":5,"name":"cargo"}}]}"#, #"{"foreground":{"pid":5,"name":"cargo"}}"#))
        XCTAssertEqual(agent("not json", claudeProcess)?.family, .claude, "a status Rex garbled: the program still says")
        XCTAssertNil(agent("not json", shell))
        XCTAssertNil(agent(claude, "{}"))
    }

    /// The input box, as Rex's `format` shows it for Claude Code, Codex and Grok (rows taken from their screens on
    /// 2026-12-17): empty, with dim words shown in it, or with words typed.
    func testTheInputBoxIsEmpty() {
        func empty(_ row: String, under: String = "") -> Bool? {
            AgentPane.inputIsEmpty(upToCursor: "first row\nsecond row\n" + "❯ ", screen: ["header", "more", row, under].joined(separator: "\r\n"))
        }
        let rule = "\u{1B}[0m\u{1B}[38;2;136;136;136m────────────────────\u{1B}[0m"
        // Claude Code: empty, its dim suggestion, typed words.
        XCTAssertEqual(empty("\u{1B}[0m\u{1B}[38;2;168;168;168m❯\u{A0}\u{1B}[0m", under: rule), true)
        XCTAssertEqual(empty("❯\u{A0}\u{1B}[0m\u{1B}[2mTry \"refactor <filepath>\"\u{1B}[0m", under: rule), true)
        XCTAssertEqual(empty("❯\u{A0}abc def", under: rule), false)
        // Codex: its dim words and its theme's braille dots in an empty box; words typed.
        let codexEmpty = "\u{1B}[0m\u{1B}[1m\u{1B}[38;2;255;255;216m\u{1B}[48;2;42;31;57m›\u{1B}[0m\u{1B}[38;2;88;80;92m\u{1B}[48;2;42;31;57m⠁\u{1B}[0m\u{1B}[2m\u{1B}[38;2;255;255;216m\u{1B}[48;2;42;31;57mAsk Codex to do anything\u{1B}[0m\u{1B}[38;2;108;101;106m\u{1B}[48;2;42;31;57m⡀\u{1B}[0m\u{1B}[38;2;255;255;216m\u{1B}[48;2;42;31;57m        \u{1B}[0m"
        let codexUnder = "\u{1B}[0m\u{1B}[38;2;255;255;216m\u{1B}[48;2;42;31;57m       \u{1B}[0m\u{1B}[38;2;61;51;71m\u{1B}[48;2;42;31;57m⢀\u{1B}[0m\u{1B}[38;2;255;255;216m\u{1B}[48;2;42;31;57m         \u{1B}[0m"
        XCTAssertEqual(empty(codexEmpty, under: codexUnder), true)
        XCTAssertEqual(empty("\u{1B}[0m\u{1B}[1m\u{1B}[38;2;255;255;216m\u{1B}[48;2;42;31;57m›\u{1B}[0m\u{1B}[38;2;255;255;216m\u{1B}[48;2;42;31;57m abc def      \u{1B}[0m", under: codexUnder), false)
        // Grok: in a border, its lower edge under it.
        let grokEmpty = "\u{1B}[0m\u{1B}[48;2;20;20;20m \u{1B}[0m\u{1B}[38;2;80;80;88m\u{1B}[48;2;20;20;20m│\u{1B}[0m\u{1B}[38;2;225;225;225m\u{1B}[48;2;20;20;20m \u{1B}[0m\u{1B}[38;2;200;200;200m\u{1B}[48;2;20;20;20m❯ \u{1B}[0m\u{1B}[38;2;225;225;225m\u{1B}[48;2;20;20;20m          \u{1B}[0m\u{1B}[38;2;80;80;88m\u{1B}[48;2;20;20;20m│\u{1B}[0m"
        let grokEdge = " ╰──────────────── Grok 4.7 (high) · always-approve ─╯ "
        XCTAssertEqual(empty(grokEmpty, under: grokEdge), true)
        XCTAssertEqual(empty(" │ ❯ abc def        │ ", under: grokEdge), false)
        // The caret moved back to the start of typed words: the caret alone would say empty; the words aren't dim.
        XCTAssertEqual(empty("❯\u{A0}abc", under: rule), false)
        // A second typed line under the prompt.
        XCTAssertEqual(empty("❯\u{A0}", under: "  and more words"), false)
        // A colour whose numbers hold a 2 is no dim: `38;2;2;2;2`.
        XCTAssertEqual(empty("❯ \u{1B}[38;2;2;2;2mtyped\u{1B}[0m", under: rule), false)
        XCTAssertEqual(empty("❯ \u{1B}[1;2mshown\u{1B}[22m", under: rule), true)
        XCTAssertEqual(empty("❯ \u{1B}[2mshown\u{1B}[22m typed", under: rule), false, "dim ends at 22")
        XCTAssertEqual(empty("❯\u{1B}[3C\u{1B}[2mshown"), true, "a move right is spaces")
        // Where the caret isn't in an input box, it can't tell.
        XCTAssertNil(empty("   maa   …/scratchpad   "), "a shell's prompt")
        XCTAssertNil(empty(""))
        XCTAssertNil(empty("Do you want to proceed?"))
        XCTAssertNil(AgentPane.inputIsEmpty(upToCursor: "\n\n\n\n\n\n", screen: "❯ "), "a cursor below the screen")
    }
}
