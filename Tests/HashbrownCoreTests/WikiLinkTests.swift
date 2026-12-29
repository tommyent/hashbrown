import XCTest
@testable import HashbrownCore

final class WikiLinkTests: XCTestCase {
    func testWikiWordsAndTargets() {
        let source = "Read [[North bank]] or [[Pilot notes#Low water|the plan]]. Try `[[Code]]`."
        let document = MDDocument.parse(source)
        let links = LinkCheck.links(in: document)
        XCTAssertEqual(links.map(\.text), ["North bank", "the plan"])
        XCTAssertEqual(links.map(\.target), ["[[North bank]]", "[[Pilot notes#Low water|the plan]]"])
        guard case .paragraph(_, let inlines)? = document.blocks.first else { return XCTFail() }
        XCTAssertEqual(inlines.plain, "Read North bank or the plan. Try [[Code]].")
        XCTAssertEqual(MarkdownSerializer.serializeInlines(inlines), source)
    }

    func testMarkdownAndCodeKeepTheirMeaning() throws {
        let text = """
        [[label]](normal.md) [[other]][ref] ![[Picture]] [[../Outside]] [[|Empty]]

        ```
        [[Example]]
        ```

        [ref]: second.md
        """
        XCTAssertEqual(LinkCheck.links(in: MDDocument.parse(text)).map(\.target), ["normal.md", "second.md"])
        let page = "# Low water\n\n[[#Low water|today]] [[#Unknown|missing]] [[Chart|<tide>]]"
        XCTAssertEqual(LinkCheck.localIssues(in: MDDocument.parse(page), base: nil).map(\.link.text), ["missing", "<tide>"])
        let html = try HTMLExporter.page(markdown: page, title: "Log", beside: nil)
        XCTAssertTrue(html.contains("href=\"#low-water\"") && html.contains("&lt;tide&gt;") && !html.contains("[[Chart"))
    }

    func testHeadingPunctuationAndSpelling() {
        let page = "# Review: next steps\n\n[[#Review: next steps|the plan]]"
        let document = MDDocument.parse(page)
        XCTAssertEqual(LinkCheck.links(in: document).map(\.text), ["the plan"])
        XCTAssertTrue(LinkCheck.localIssues(in: document, base: nil).isEmpty)
        let note = "[[Qrtly#Goals|the plann]]"
        let ignored = SpellCheck.ignoredRanges(in: note)
        XCTAssertTrue(SpellCheck.intersects((note as NSString).range(of: "Qrtly"), anyOf: ignored))
        XCTAssertFalse(SpellCheck.intersects((note as NSString).range(of: "plann"), anyOf: ignored))
        XCTAssertTrue(SpellCheck.isLinkTarget(displayed: "Qrtly", target: "[[Qrtly]]"))
        XCTAssertFalse(SpellCheck.isLinkTarget(displayed: "the plann", target: note))
    }

    func testResolutionAndBacklinks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = URL(fileURLWithPath: FolderScan.real(root), isDirectory: true)
        func write(_ path: String, _ source: String) throws -> URL {
            let file = folder.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(source.utf8).write(to: file)
            return file
        }
        let log = try write("East/Harbor log.md", "# Reports\n\n[[Harbor log]]")
        let west = try write("West/Harbor log.md", "# Other")
        let local = try write("East/Plan.md", "[[Harbor log]] [[Harbor log#Reports|again]]")
        let remote = try write("Pilot.md", "[plan](East/Harbor%20log.md#reports)")
        let example = try write("Code.md", "`[[East/Harbor log]]` [[Harbor log]]")
        let files = WikiFiles([log, west, local, remote, example, remote])
        XCTAssertEqual(files.backlinks(to: log), [local, remote])
        let joined = WikiFiles([log, west]).adding([west, local, remote, example, remote])
        XCTAssertEqual(joined.files, files.files, "added files keep their order, each once")
        let link = try XCTUnwrap(WikiLink("[[Harbor log]]"))
        XCTAssertEqual(joined.matches(link, beside: folder), files.matches(link, beside: folder))
        let doc = MDDocument.parse("[[Harbor log]] [[East/Harbor log#Reports]] [[West/Harbor log.md#Reports]] [[Gone]]")
        let problems = LinkCheck.localIssues(in: doc, base: folder, wikiFiles: files)
        XCTAssertEqual(problems.map(\.link.text), ["Harbor log", "West/Harbor log.md#Reports", "Gone"])
        XCTAssertTrue(problems.first?.problem.contains("Several") == true)
    }
}
