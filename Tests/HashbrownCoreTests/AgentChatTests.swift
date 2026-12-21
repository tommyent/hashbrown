import XCTest
@testable import HashbrownCore

/// The chat's rules. What it writes is held in the app checks, which have a home folder of their own.
final class AgentChatTests: XCTestCase {
    func testTheLineSaysHowToAnswer() {
        func line(comments: Int = 0, edited: Bool = false, changed: Bool = false, unread: Bool = false, note: String = "", path: String = "/n/plan.md", chat: String = "/n/plan.md") -> String? {
            AgentChat.line(name: "plan.md", path: path, chat: chat, comments: comments, edited: edited, changed: changed, unread: unread, note: note, command: "/A/hashbrown")
        }
        let answer = " (I'm reading in Hashbrown, not here. Answer with: /A/hashbrown chat /n/plan.md --reply '<your answer>')"
        XCTAssertNil(line())
        XCTAssertNil(line(changed: true), "a change alone may be the agent's own: nothing to say")
        XCTAssertEqual(line(unread: true), "Please read plan.md: /n/plan.md." + answer)
        XCTAssertEqual(line(unread: true, note: "Why?"), "About plan.md in Hashbrown (/n/plan.md): Why?" + answer)
        XCTAssertEqual(line(note: "Why\nFriday?"), "About plan.md in Hashbrown (/n/plan.md): Why Friday?" + answer)
        XCTAssertEqual(line(changed: true, note: "Now?"), "About plan.md in Hashbrown (/n/plan.md): Now? The file changed since my last message, so re-read it." + answer)
        XCTAssertEqual(line(comments: 1, changed: true),
                       "I left 1 comment on plan.md in Hashbrown. Read it with `/A/hashbrown comments /n/plan.md --json`, reply with --reply, and re-read the file." + answer)
        XCTAssertEqual(line(note: "Look", path: "/copy/it's.md", chat: "/n/my plan.md"),
                       "About plan.md in Hashbrown ('/copy/it'\\''s.md'): Look (I'm reading in Hashbrown, not here. Answer with: /A/hashbrown chat '/n/my plan.md' --reply '<your answer>')")
    }

    func testAChatIsKeptUnderWhereTheFileReallyIs() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.md"), link = folder.appendingPathComponent("link.md")
        try Data("a".utf8).write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let path = AgentChat.path(file)
        XCTAssertTrue(path.hasPrefix("/private/var/"), path)
        XCTAssertEqual(AgentChat.path(link), path)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(AgentChat.path(file), path, "a file that's gone keeps its chat")
        XCTAssertEqual(AgentChat.path(URL(fileURLWithPath: path)), path, "the path the agent was given leads to the same chat")
    }

    func testAPanesAgentIsNamedAsAPersonWould() {
        func listed(title: String, label: String = "shell", folder: String = "/p/hashbrown", status: String = #"{"records":[{"state":"working","app":"claude-code","owner":{"pid":7}}]}"#) -> PaneAgent? {
            AgentPane.listed(pane: "block:1", label: label, status: Data(status.utf8),
                             process: Data(#"{"foreground":{"pid":7,"name":"claude","argv0":"claude","cwd":"\#(folder)"}}"#.utf8),
                             title: (try? JSONSerialization.data(withJSONObject: ["title": title])) ?? Data())
        }
        XCTAssertEqual(listed(title: "✳ Release checks"), PaneAgent(id: "block:1", name: "Release checks", family: .claude, state: "working", folder: "/p/hashbrown", pid: 7))
        XCTAssertEqual(listed(title: "⠂ Release checks")?.name, "Release checks")
        XCTAssertEqual(listed(title: "claude", label: "hb-send")?.name, "hb-send")
        XCTAssertEqual(listed(title: "✳ Claude Code")?.name, "hashbrown")
        XCTAssertEqual(listed(title: "", folder: "")?.name, "Claude")
        XCTAssertNil(AgentPane.listed(pane: "block:1", label: "x", status: Data(#"{"records":[]}"#.utf8),
                                      process: Data(#"{"foreground":{"pid":9,"name":"zsh","argv0":"-zsh"}}"#.utf8), title: Data()))
        XCTAssertTrue(listed(title: "a")!.works(on: "/p/hashbrown/docs/a.md"))
        XCTAssertFalse(listed(title: "a")!.works(on: "/p/hashbrown-site/a.md"))
        XCTAssertFalse(listed(title: "a", folder: "/")!.works(on: "/a.md"))
    }

    func testOnlyTerminalPanesAreAsked() {
        let blocks = #"{"blocks":[{"block_id":"block:1","label":"shell","flavor":"com.superlogical.terminal.shell"},{"block_id":"block:2","flavor":"com.superlogical.browser"}]}"#
        XCTAssertEqual(AgentPane.terminals(Data(blocks.utf8)).map(\.pane), ["block:1"])
        XCTAssertEqual(AgentPane.sessions(Data(#"{"sessions":[{"session_id":"session:1"},{"session_id":"session:2"}]}"#.utf8)), ["session:1", "session:2"])
    }
}
