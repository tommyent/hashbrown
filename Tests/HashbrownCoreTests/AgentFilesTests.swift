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
        XCTAssertEqual(detect(from: "codex-test", processes: chain).family, .codex, "a family named in --from counts")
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
        let copy = AgentFiles.copyURL(for: "/tmp/a/report.md", sender: sender, in: folder)
        XCTAssertEqual(copy.deletingLastPathComponent().path, "/Users/me/Documents/Hashbrown/From agents/codex-test")
        XCTAssertTrue(copy.lastPathComponent.hasPrefix("report-") && copy.pathExtension == "md", copy.lastPathComponent)
        XCTAssertEqual(copy, AgentFiles.copyURL(for: "/tmp/a/report.md", sender: sender, in: folder), "the same file goes to the same copy")
        XCTAssertNotEqual(copy, AgentFiles.copyURL(for: "/tmp/b/report.md", sender: sender, in: folder), "two files of one name don't share a copy")
        let odd = AgentFiles.copyURL(for: "/tmp/notes", sender: AgentSender(name: "../a/b:c", family: .other), in: folder)
        XCTAssertEqual(odd.deletingLastPathComponent().lastPathComponent, "-a-b-c")
        XCTAssertEqual(odd.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent, "From agents", "a sender's name never leaves the folder")
        XCTAssertFalse(odd.lastPathComponent.contains("."))
        XCTAssertEqual(AgentFiles.copyURL(for: "/tmp/x.md", sender: AgentSender(name: "...", family: .other), in: folder).deletingLastPathComponent().lastPathComponent, "Agent")
        XCTAssertEqual(AgentFiles.defaultFolder(home: URL(fileURLWithPath: "/Users/me")).path, "/Users/me/Documents/Hashbrown")
    }

    /// Folder Review's rule: marked at the file's date, so a file changed since is unread again.
    func testTheReadMark() {
        var record = AgentRecord(path: "/tmp/r.md", sender: AgentSender(name: "a", family: .claude), opened: 10)
        XCTAssertFalse(AgentFiles.isRead(record, stamp: 100), "never marked")
        record.read = 100
        XCTAssertTrue(AgentFiles.isRead(record, stamp: 100))
        XCTAssertFalse(AgentFiles.isRead(record, stamp: 101), "changed since it was marked")
        XCTAssertFalse(AgentFiles.isRead(record, stamp: nil), "gone, with no copy")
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
}
