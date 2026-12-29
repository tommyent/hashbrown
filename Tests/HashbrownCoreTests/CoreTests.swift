import CryptoKit
import XCTest
@testable import HashbrownCore

/// What a piece of work on another thread came back with (see `onSmallStack`).
private final class SmallStackResult: @unchecked Sendable { var value: Any? }

/// Plain git, as a person would run it in `folder`, for the fixtures and the controls the git tests compare against:
/// not Hashbrown's (`GitTool`, which runs in its sandbox). The user's own settings and hooks are left out.
@discardableResult
private func plainGit(_ folder: URL, _ arguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", folder.path, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false"] + arguments
    process.environment = ["HOME": FileManager.default.temporaryDirectory.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return (-1, "") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

final class CoreTests: XCTestCase {
    func testKitchenSinkStructure() {
        let source = """
        # Hello

        A **bold** and *italic* and ***both*** word with `code` and ~~gone~~.

        Line one
        line two

        - [ ] todo
        - [x] done
          - nested

        1. First

        > [!WARNING] Careful
        > The pan is hot

        | Name | Qty |
        | --- | ---: |
        | Eggs | 2 |

        ```swift
        let x = 1
        ```

        $$
        E = mc^2
        $$

        Inline $a^2$ here.

        ```mermaid
        flowchart LR
          A[File] --> B[Hashbrown]
        ```

        See https://example.com and ada@example.com.

        ![patty](./patty.png)

        ---
        """
        let blocks = MarkdownParser.parse(source)
        let dump = MarkdownDump.structure(blocks)
        XCTAssertTrue(dump.contains("h1: Hello"))
        XCTAssertTrue(dump.contains("**bold**"))
        XCTAssertTrue(dump.contains("*italic*"))
        XCTAssertTrue(dump.contains("***both***"))
        XCTAssertTrue(dump.contains("`code`"))
        XCTAssertTrue(dump.contains("~~gone~~"))
        XCTAssertTrue(dump.contains("Line one\nline two"))
        XCTAssertTrue(dump.contains("[ ] todo"))
        XCTAssertTrue(dump.contains("[x] done"))
        XCTAssertTrue(dump.contains("- nested"))
        XCTAssertTrue(dump.contains("ol1:"))
        XCTAssertTrue(dump.contains("callout.warning: Careful"))
        XCTAssertTrue(dump.contains("The pan is hot"))
        XCTAssertTrue(dump.contains("table: Name | Qty || Eggs | 2"))
        XCTAssertTrue(dump.contains("code.swift: let x = 1"))
        XCTAssertTrue(dump.contains("math: E = mc^2"))
        XCTAssertTrue(dump.contains("$a^2$"))
        XCTAssertTrue(dump.contains("code.mermaid:"))
        XCTAssertTrue(dump.contains("https://example.com"))
        XCTAssertTrue(dump.contains("[ada@example.com](mailto:ada@example.com)"), dump)
        XCTAssertTrue(dump.contains("image: patty ./patty.png"))
        XCTAssertTrue(dump.contains("rule"))

        let again = MarkdownDump.structure(MarkdownParser.parse(MarkdownSerializer.serialize(blocks)))
        XCTAssertEqual(again, dump)
    }

    func testSingleNewlinesStay() {
        let blocks = MarkdownParser.parse("alpha\nbeta\n")
        XCTAssertEqual(MarkdownDump.structure(blocks), "p: alpha\nbeta")
    }

    func testBoldAndItalicTogether() {
        let blocks = MarkdownParser.parse("***hot*** and **_crisp_**")
        let dump = MarkdownDump.structure(blocks)
        XCTAssertTrue(dump.contains("***hot***"))
    }

    func testQuartoKindAndJSON() {
        XCTAssertEqual(FilePrep.detect(filename: "notes.qmd"), .markdown)
        XCTAssertEqual(FilePrep.detect(filename: "data.json"), .json)
        XCTAssertEqual(FilePrep.detect(filename: "report.html"), .html)
        XCTAssertEqual(FilePrep.detect(filename: "report.HTM"), .html)
        XCTAssertEqual(FilePrep.detect(filename: "a.yaml"), .yaml)
        XCTAssertEqual(FilePrep.detect(filename: "a.csv"), .csv)
        let pretty = FilePrep.prettyJSON(#"{"b":1,"a":[2]}"#)!
        XCTAssertTrue(pretty.contains("\n"))
        XCTAssertTrue(pretty.contains("\"b\""))
        let big = PreparedFile(text: "", kind: .json, highlight: false, originalByteCount: FilePrep.plainThreshold + 1)
        XCTAssertFalse(FilePrep.prepare(data: Data(count: FilePrep.plainThreshold + 1), filename: "x.json").highlight)
        _ = big
    }

    func testHTMLFilePreviewKeepsSourceAndBlocksActiveContent() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/hostile.html")
        let source = try String(contentsOf: fixture, encoding: .utf8)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hb-html-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("hostile.html")
        try source.write(to: file, atomically: true, encoding: .utf8)
        try Data([0x89, 0x50, 0x4e, 0x47]).write(to: folder.appendingPathComponent("local.png"))
        let preview = HTMLFilePreview.make(source, beside: file)
        XCTAssertEqual(FilePrep.prepare(data: Data(source.utf8), filename: "hostile.html").text, source, "Source keeps the file's exact text")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), source, "opening a preview never writes the file")
        XCTAssertTrue(preview.contains("<h1>Report</h1>"))
        XCTAssertTrue(preview.contains("<table>") && preview.contains("<pre><code>print(&quot;safe&quot;)</code></pre>") && preview.contains("<ul>"),
                      "headings, tables, code and lists survive into the preview")
        XCTAssertTrue(preview.contains("data:image/png;base64,iVBORw=="), "the image in the file's folder is embedded")
        XCTAssertTrue(preview.contains("https://example.com/report"), "web links remain for an owner's click")
        for blocked in ["<script", "window.evil", "<form", "<input", "<button", "<iframe", "<object", "example.invalid", "file:///etc/passwd", "outside.png"] {
            XCTAssertFalse(preview.contains(blocked), blocked)
        }
        XCTAssertTrue(preview.contains("default-src 'none'"))
        XCTAssertTrue(preview.contains("form-action 'none'"))
    }

    /// Static content an HTML report draws with (Fable F4, Astra F19; the owner's A16): a button is kept as an inert box
    /// with its style and label, and inline SVG is drawn, its geometry and text only. Scripts stay out.
    func testHTMLPreviewKeepsStaticButtonsAndSVG() {
        let preview = HTMLFilePreview.make(#"""
            <button style="background:#fbdd0c" class="swatch" data-copy="#fbdd0c" onclick="copy()" aria-label="Copy #fbdd0c">Yellow</button>
            <svg viewBox="0 0 10 10" width="40" onload="evil()"><rect width="10" height="10" fill="#4e9fec"/><text x="1" y="9" font-size="3">Label</text><script>evil()</script><a href="https://example.invalid"><circle r="2"/></a></svg>
            """#, beside: nil)
        XCTAssertTrue(preview.contains(#"style="background:#fbdd0c""#) && preview.contains(">Yellow</button>") && preview.contains(#"aria-label="Copy #fbdd0c""#),
                      "a button keeps its look, label and name")
        XCTAssertTrue(preview.contains(#"type="button""#) && preview.contains(#"tabindex="-1""#), "and can't submit or take focus")
        XCTAssertTrue(preview.contains(#"viewBox="0 0 10 10""#) && preview.contains("<rect") && preview.contains(##"fill="#4e9fec""##) && preview.contains(">Label</text>"),
                      "inline SVG keeps its shapes and words")
        for gone in ["onclick", "copy()", "data-copy", "onload", "evil", "<script", "example.invalid", "<a "] {
            XCTAssertFalse(preview.contains(gone), gone)
        }
        XCTAssertTrue(HTMLFilePreview.hasVisibleContent("<svg viewBox=\"0 0 4 4\"><circle r=\"2\"/></svg>"), "a page of SVG has something to show")
        let nested = HTMLFilePreview.make("<svg><text>Shown<script>hidden()</script><foreignObject>gone</foreignObject></text></svg>", beside: nil)
        XCTAssertTrue(nested.contains("Shown") && !nested.contains("hidden()") && !nested.contains("gone"), "nor the words of what's left out inside a label")
    }

    /// What the preview leaves out, counted for the bar's note: each hidden thing once, however much is inside it.
    func testHTMLPreviewCountsWhatItHides() {
        let hidden = HTMLFilePreview.hidden("<script>a()</script><canvas></canvas><form><input><select><option>x</option></select></form><iframe></iframe><video></video><button>Kept</button><svg></svg><meta charset=\"utf-8\">")
        XCTAssertEqual(hidden.map { "\($0.count) \($0.kind)" }, ["1 script", "1 canvas", "1 form", "1 frame", "1 video"])
        XCTAssertEqual(HTMLFilePreview.hiddenNote(hidden), "5 items hidden: a script, a canvas, a form, a frame, a video")
        XCTAssertEqual(HTMLFilePreview.hiddenNote(HTMLFilePreview.hidden("<script></script><script></script>")), "2 items hidden: 2 scripts")
        XCTAssertNil(HTMLFilePreview.hiddenNote([]))
    }

    func testBlankHTMLPreviewExplainsOnlyActualOmissions() {
        XCTAssertTrue(HTMLFilePreview.blankPreviewExplanation("<script>draw()</script>").contains("scripts"))
        XCTAssertTrue(HTMLFilePreview.blankPreviewExplanation("<canvas></canvas>").contains("omits"))
        for source in ["<style>p::before { content: 'Hi' }</style>", "<head><title>Report</title></head>", "<!-- <script>not a tag</script> -->"] {
            XCTAssertFalse(HTMLFilePreview.blankPreviewExplanation(source).contains("scripts"), source)
            XCTAssertFalse(HTMLFilePreview.blankPreviewExplanation(source).contains("omits"), source)
        }
    }

    func testHTMLPreviewCannotFollowLocalEscapeOrSymlink() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("hb-html-path-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("report")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let outside = root.appendingPathComponent("outside.png")
        try Data("private".utf8).write(to: outside)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("linked.png"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("linked-dir"), withDestinationURL: root)
        let html = HTMLFilePreview.make(#"<img src="linked.png"><img src="linked-dir/outside.png"><img src="../outside.png"><img src="file:///etc/passwd"><a href="../outside.png">outside</a>"#,
                                        beside: folder.appendingPathComponent("index.html"))
        XCTAssertFalse(html.contains("cHJpdmF0ZQ=="), "a symlink outside the folder is not read")
        XCTAssertFalse(html.contains("file:///etc/passwd"))
        XCTAssertFalse(html.contains("outside.png"))
    }

    func testHTMLFileLinksAllowOnlyRegularDocumentsAndImages() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("hb-html-links-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("report")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let good = folder.appendingPathComponent("note.md")
        let command = folder.appendingPathComponent("run.command")
        let executable = folder.appendingPathComponent("run.txt")
        let outside = root.appendingPathComponent("secret.md")
        for url in [good, command, executable, outside] { try Data("text".utf8).write(to: url) }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let aliasData = try outside.bookmarkData(options: [.suitableForBookmarkFile], includingResourceValuesForKeys: nil, relativeTo: nil)
        let alias = folder.appendingPathComponent("alias.alias")
        try URL.writeBookmarkData(aliasData, to: alias)
        let disguisedAlias = folder.appendingPathComponent("alias.md")
        try fm.moveItem(at: alias, to: disguisedAlias)
        XCTAssertEqual(try disguisedAlias.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile, true)
        let app = folder.appendingPathComponent("Program.app")
        try fm.createDirectory(at: app, withIntermediateDirectories: false)

        XCTAssertEqual(HTMLFilePreview.safeLocalLink(good, inside: folder)?.lastPathComponent, "note.md")
        for denied in [command, executable, disguisedAlias, app, outside] {
            XCTAssertNil(HTMLFilePreview.safeLocalLink(denied, inside: folder), denied.lastPathComponent)
        }
        let preview = HTMLFilePreview.make(#"<a href="note.md">note</a><a href="run.command">run</a><a href="run.txt">exec</a><a href="alias.md">alias</a><a href="Program.app">app</a>"#,
                                           beside: folder.appendingPathComponent("index.html"))
        XCTAssertTrue(preview.contains("href=\"file:"))
        XCTAssertEqual(preview.components(separatedBy: "href=\"file:").count - 1, 1, "only the safe document link survives")
    }

    func testHTMLPreviewRejectsHiddenCSSURLsAndKeepsOnlyStaticSVG() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("hb-html-css-\(UUID().uuidString)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let svg = ##"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 20"><path d="M0 0h20" fill="#123"/><script>window.bad=1</script><image href="http://127.0.0.1:18765/svg.png"/></svg>"##
        try Data(svg.utf8).write(to: folder.appendingPathComponent("pic.svg"))
        let safeSVG = try XCTUnwrap(SafeSVG.make(Data(svg.utf8)))
        let cleaned = try XCTUnwrap(String(data: safeSVG, encoding: .utf8))
        XCTAssertTrue(cleaned.contains("<path") && cleaned.contains("viewBox=\"0 0 20 20\""))
        XCTAssertFalse(cleaned.contains("<script") || cleaned.contains("<image") || cleaned.contains("href="))

        let source = #"""
        <style>h1 { color: red }</style>
        <style>@\69 mport "http://127.0.0.1:18765/import.css"</style>
        <style>.x { background: \75 rl(http://127.0.0.1:18765/bg.png) }</style>
        <div style="background:\75 rl(http://127.0.0.1:18765/attr.png)"></div>
        <div style="background-image:image-set('http://127.0.0.1:18765/set.png' 1x)"></div>
        <img src="data:image/svg+xml,<svg onload='window.bad=1'></svg>">
        <img src="pic.svg">
        """#
        let preview = HTMLFilePreview.make(source, beside: folder.appendingPathComponent("index.html"))
        XCTAssertTrue(preview.contains("h1 { color: red }"), "ordinary CSS is retained")
        XCTAssertFalse(preview.contains("127.0.0.1") || preview.contains("image-set") || preview.contains("\\75 rl") || preview.contains("\\69 mport"))
        XCTAssertEqual(preview.components(separatedBy: "data:image/svg+xml;base64,").count - 1, 1,
                       "only the sanitized same-folder SVG is embedded")
    }

    func testHTMLInlineImagesUseTheSameEightMiBLimitAsLocalAssets() {
        let atLimit = Data(repeating: 0x41, count: 8 * 1024 * 1024).base64EncodedString()
        let overLimit = Data(repeating: 0x41, count: 8 * 1024 * 1024 + 1).base64EncodedString()
        XCTAssertNotNil(HTMLFilePreview.inlineImage("data:image/png;base64,\(atLimit)"))
        XCTAssertNil(HTMLFilePreview.inlineImage("data:image/png;base64,\(overLimit)"))
        XCTAssertNil(HTMLFilePreview.inlineImage("data:image/svg+xml;base64,PHN2Zz48L3N2Zz4="))
        XCTAssertNil(HTMLFilePreview.inlineImage("data:image/png;base64,not base64"))
    }

    func testHTMLSourceKeepsLeadingUTF8BOM() {
        let original = Data([0xEF, 0xBB, 0xBF]) + Data("<h1>Report</h1>\r\n".utf8)
        let prepared = FilePrep.prepare(data: original, filename: "report.html")
        XCTAssertEqual(prepared.text, "\u{FEFF}<h1>Report</h1>\r\n")
        XCTAssertEqual(Data(prepared.text.utf8), original)
    }

    func testHTMLPreviewOmitsFencedFrames() {
        let preview = HTMLFilePreview.make(#"<fencedframe src="https://example.invalid/secret"><p>hidden</p></fencedframe><h1>Visible</h1>"#,
                                           beside: nil)
        XCTAssertFalse(preview.contains("fencedframe") || preview.contains("example.invalid") || preview.contains("hidden"))
        XCTAssertTrue(preview.contains("<h1>Visible</h1>"))
    }

    // MARK: JSON, shown re-indented and otherwise as it is in the file

    /// JSON without the space between its tokens: what must be the same before and after it's re-indented.
    private func tokens(_ json: String) -> [UInt8] {
        var out: [UInt8] = []
        var inString = false, escaped = false
        for byte in json.utf8 {
            if inString {
                out.append(byte)
                if escaped { escaped = false } else if byte == UInt8(ascii: "\\") { escaped = true } else if byte == UInt8(ascii: "\"") { inString = false }
            } else if ![32, 9, 10, 13].contains(byte) {
                out.append(byte)
                inString = byte == UInt8(ascii: "\"")
            }
        }
        return out
    }

    func testJSONKeepsItsKeyOrder() {
        // JSONSerialization, which did this before, sorted the keys, wrote the address with \/ and made 1.0 a 1.
        let shown = FilePrep.prettyJSON(#"{"zeta":1,"alpha":{"url":"https://example.com/a/b","n":1.0},"list":[3,1,2],"alpha":"twice"}"#)
        XCTAssertEqual(shown, """
        {
          "zeta": 1,
          "alpha": {
            "url": "https://example.com/a/b",
            "n": 1.0
          },
          "list": [
            3,
            1,
            2
          ],
          "alpha": "twice"
        }

        """)
    }

    func testJSONKeepsItsEscapes() {
        let source = #"{"slash":"a\/b","plain":"a/b","accent":"\u00e9 é","pair":"\ud83d\ude00 😀","quote":"say \"hi\"","back":"C:\\dir\\","tab":"a\tb","控":"\u63a7"}"#
        let shown = FilePrep.prettyJSON(source) ?? ""
        for piece in [#""a\/b""#, #""a/b""#, #""\u00e9 é""#, #""\ud83d\ude00 😀""#, #""say \"hi\"""#, #""C:\\dir\\""#, #""a\tb""#, #""控": "\u63a7""#] {
            XCTAssertTrue(shown.contains(piece), piece)
        }
        XCTAssertEqual(tokens(shown), tokens(source))
    }

    func testJSONKeepsItsNumbers() {
        let source = "[1.0, 1e10, 1E+10, -0, 0.1000, 12345678901234567890123, 1.7976931348623157e308, -1.5e-7, 9007199254740993]"
        XCTAssertEqual(FilePrep.prettyJSON(source), "[\n  1.0,\n  1e10,\n  1E+10,\n  -0,\n  0.1000,\n  12345678901234567890123,\n  1.7976931348623157e308,\n  -1.5e-7,\n  9007199254740993\n]\n")
    }

    func testJSONEmptyObjectsAndArraysStayTogether() {
        XCTAssertEqual(FilePrep.prettyJSON(#"{"a":{},"b":[],"c":{ },"d":[ \#n ],"e":[[],{}]}"#), """
        {
          "a": {},
          "b": [],
          "c": {},
          "d": [],
          "e": [
            [],
            {}
          ]
        }

        """)
        XCTAssertEqual(FilePrep.prettyJSON("{}"), "{}\n")
        XCTAssertEqual(FilePrep.prettyJSON(" [ ] "), "[]\n")
    }

    func testJSONStringsHoldingBracketsCommasAndQuotesAreLeftAlone() {
        let source = #"{"a{b}[c],d:e\"f":"{\"x\":[1,2]}, \\\" :","  spaces  ":"  kept  ","":"[","nl":"line\nbreak"}"#
        let shown = FilePrep.prettyJSON(source) ?? ""
        XCTAssertEqual(shown, """
        {
          "a{b}[c],d:e\\"f": "{\\"x\\":[1,2]}, \\\\\\" :",
          "  spaces  ": "  kept  ",
          "": "[",
          "nl": "line\\nbreak"
        }

        """)
        XCTAssertEqual(tokens(shown), tokens(source))
    }

    func testJSONThatIsNotJSONIsShownAsItIs() {
        for broken in [#"{"a":1,}"#, "[1,]", "[1, \n ]", "{a:1}", "[1 2]", #"{"a":"never closed}"#, "// a comment\n{}", #"{"a":1}}"#, "[1,2", "{'a':1}", "", "   ", #"{"a" 1}"#, "[01]", "nope"] {
            XCTAssertNil(FilePrep.prettyJSON(broken), broken)
            XCTAssertEqual(FilePrep.prepare(data: Data(broken.utf8), filename: "x.json").text, broken, broken)
        }
        // A value on its own is JSON; a byte-order mark before it isn't part of it.
        XCTAssertEqual(FilePrep.prettyJSON(#""just a string""#), "\"just a string\"\n")
        XCTAssertEqual(FilePrep.prettyJSON("  12.50 "), "12.50\n")
        XCTAssertEqual(FilePrep.prettyJSON("null"), "null\n")
        XCTAssertEqual(FilePrep.prettyJSON("\u{FEFF}{\"a\":true}"), "{\n  \"a\": true\n}\n")
        // Already set out, with Windows line ends and tabs: the same tokens, set out again; and doing it twice changes nothing.
        let spaced = "{\r\n\t\"a\" : [ 1 ,\r\n\t\t2 ] ,\r\n\t\"b\" : null\r\n}\r\n"
        let shown = FilePrep.prettyJSON(spaced) ?? ""
        XCTAssertEqual(shown, "{\n  \"a\": [\n    1,\n    2\n  ],\n  \"b\": null\n}\n")
        XCTAssertEqual(FilePrep.prettyJSON(shown), shown)
        XCTAssertEqual(FilePrep.prepare(data: Data(spaced.utf8), filename: "x.json").text, shown)
    }

    func testALargeJSONFileIsReindentedInGoodTime() {
        // Over the 4 MB mark, past which a file is shown without syntax colours.
        var source = "["
        var index = 0
        while source.utf8.count <= FilePrep.plainThreshold + 200_000 {
            source += #"{"zeta":\#(index),"alpha":{"url":"https:\/\/example.com\/a\/\#(index)","n":1.0,"tags":["x","y{z}"],"note":"é \"quoted\", [not a list]"},"empty":{}},"#
            index += 1
        }
        source = String(source.dropLast()) + "]"
        let started = Date()
        let shown = FilePrep.prettyJSON(source)
        let seconds = Date().timeIntervalSince(started)
        XCTAssertNotNil(shown)
        XCTAssertLessThan(seconds, 5)
        XCTAssertEqual(tokens(shown ?? ""), tokens(source))
        XCTAssertTrue(shown?.hasPrefix("[\n  {\n    \"zeta\": 0,\n    \"alpha\": {\n      \"url\": \"https:\\/\\/example.com\\/a\\/0\",\n      \"n\": 1.0,") == true, String((shown ?? "").prefix(120)))
        let prepared = FilePrep.prepare(data: Data(source.utf8), filename: "big.json")
        XCTAssertFalse(prepared.highlight)
        XCTAssertEqual(prepared.text, shown)
        print("      (re-indenting \(source.utf8.count / 1_000_000) MB of JSON, \(index) objects: \(Int(seconds * 1000)) ms in this build)")
    }

    func testCSVQuotes() {
        let table = CSVTable.parse("name,note\n\"hash, brown\",\"she said \"\"hi\"\"\"\n")
        XCTAssertEqual(table.rows.count, 2)
        XCTAssertEqual(table.rows[1][0], "hash, brown")
        XCTAssertEqual(table.rows[1][1], "she said \"hi\"")
        let parsed = CSVTable.parse(table.serialized())
        XCTAssertEqual(parsed.rows[1][0], "hash, brown")
    }

    func testLicense() throws {
        let signer = Curve25519.Signing.PrivateKey()
        let publicKey = signer.publicKey.rawRepresentation.base64EncodedString()
        let key = try LicenseKey.issue(name: "Ada", order: "A-1", privateKey: signer)
        XCTAssertEqual(LicenseKey.verify(key, publicKey: publicKey), License(name: "Ada", order: "A-1"))
        // Wrapped across lines in an email, it still works.
        XCTAssertNotNil(LicenseKey.verify(" " + key.prefix(30) + "\n" + key.dropFirst(30) + "\n", publicKey: publicKey))
        // Another signer's key, a changed buyer, and junk all fail.
        let stranger = try LicenseKey.issue(name: "Ada", order: "A-1", privateKey: Curve25519.Signing.PrivateKey())
        XCTAssertNil(LicenseKey.verify(stranger, publicKey: publicKey))
        let parts = key.split(separator: ".")
        let forged = "HB1.\(Data(#"{"n":"Eve","o":"A-1"}"#.utf8).base64EncodedString()).\(parts[2])"
        XCTAssertNil(LicenseKey.verify(forged, publicKey: publicKey))
        XCTAssertNil(LicenseKey.verify("HB-CRIS-PY84-RGGG"))
        XCTAssertNil(LicenseKey.verify("nope"))
        XCTAssertNotNil(Data(base64Encoded: LicenseKey.publicKey), "the built-in public key must be set")
    }

    /// JSON Lines opens (Fable F17: `.jsonl` opened nothing and said nothing): shown as written, one document a line, its
    /// keys coloured; the bundle declares the type for both its extensions and names it as one it opens.
    func testJSONLinesOpen() throws {
        let text = "{\"event\": \"start\", \"n\": 1}\n{\"event\": \"stop\", \"n\": 2}\n"
        for name in ["events.jsonl", "events.ndjson"] {
            let prepared = FilePrep.prepare(data: Data(text.utf8), filename: name)
            XCTAssertEqual(prepared.kind, .code(language: "json"), name)
            XCTAssertEqual(prepared.text, text, "\(name): as written, not re-indented")
        }
        XCTAssertEqual(Highlighter.highlight(text, language: "json").filter { $0.kind == .key }.count, 4)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("Support/Info.plist")), format: nil) as? [String: Any]
        let declared = (plist?["UTImportedTypeDeclarations"] as? [[String: Any]] ?? []).first { declaration in
            ((declaration["UTTypeTagSpecification"] as? [String: Any])?["public.filename-extension"] as? [String]) == ["jsonl", "ndjson"]
        }
        let identifier = declared?["UTTypeIdentifier"] as? String
        let opened = (plist?["CFBundleDocumentTypes"] as? [[String: Any]] ?? []).contains { ($0["LSItemContentTypes"] as? [String]) == [identifier ?? "?"] }
        XCTAssertTrue(identifier != nil && opened, "Info.plist declares JSON Lines and opens it")
    }

    /// Folders and HTML are declared (Fable F13): `open -a Hashbrown <folder>` did nothing, and Finder didn't offer
    /// Hashbrown for `.html`. Both as a viewer, never the owner.
    func testFoldersAndHTMLAreDeclared() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appendingPathComponent("Support/Info.plist")), format: nil) as? [String: Any]
        let types = plist?["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        for type in ["public.folder", "public.html"] {
            let entry = types.first { ($0["LSItemContentTypes"] as? [String]) == [type] }
            XCTAssertEqual(entry?["CFBundleTypeRole"] as? String, "Viewer", type)
            XCTAssertEqual(entry?["LSHandlerRank"] as? String, "Alternate", type)
        }
    }

    /// The code names the app and its Finder preview by identifier; the bundles get theirs from Support/.
    func testIdentifiersMatchTheBundles() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func identifier(_ name: String) throws -> String? {
            let data = try Data(contentsOf: root.appendingPathComponent("Support/\(name)"))
            return (try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])?["CFBundleIdentifier"] as? String
        }
        XCTAssertEqual(try identifier("Info.plist"), AppIdentity.bundle)
        XCTAssertEqual(try identifier("QuickLookInfo.plist"), AppIdentity.quickLook)
        XCTAssertTrue(AppIdentity.quickLook.hasPrefix(AppIdentity.bundle + "."), "macOS loads an extension only under its app's identifier")
    }

    /// The paid spot in the toolbar reads "Supported by", and who has it is a supporter. Nothing is served
    /// to anyone or picked for them, so it isn't called ads or a sponsor: not in the app's words, and not in
    /// its code, scripts or notes, where the old words would find their way back onto the screen.
    func testThePaidSpotIsNeverCalledAdsOrASponsor() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        // The notes aren't in git, so a fresh clone has none.
        let notes = root.appendingPathComponent("CLAUDE.local.md")
        var files = FileManager.default.fileExists(atPath: notes.path) ? [notes] : []
        for folder in ["Sources", "scripts", "Support"] {
            let inside = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
            files += inside.filter { ["swift", "sh", "plist", "entitlements", "md"].contains($0.pathExtension) }
        }
        XCTAssertGreaterThan(files.count, 30, "the app's sources are there to read")
        let words = try NSRegularExpression(pattern: #"\bads?\b|sponsor"#, options: .caseInsensitive)
        var found: [String] = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for (number, line) in text.components(separatedBy: "\n").enumerated() {
                // One keeps its word: signing "ad hoc".
                let read = line.replacingOccurrences(of: "ad hoc", with: "")
                if words.firstMatch(in: read, range: NSRange(read.startIndex..., in: read)) != nil { found.append("\(file.lastPathComponent):\(number + 1)") }
            }
        }
        XCTAssertEqual(found, [])
    }

    func testSettingsCarryOverFromTheOldIdentifier() {
        // On dictionaries, not on real settings: macOS keeps an empty file in ~/Library/Preferences for every
        // name a test has written settings under, and this test used to make three new names each run.
        let workspaces = Data(#"[{"name":"Notes","folders":["file:///tmp/notes/"],"expanded":[]}]"#.utf8)
        let old: [String: Any] = ["licenseKey": "HB1.a.b", "zoom": 1.25, "darkTheme": "nord", "workspaces": workspaces]
        // A setting already made under the new identifier is kept.
        guard let carried = AppIdentity.carriedOver(old, into: ["zoom": 0.9]) else { return XCTFail("nothing came over") }
        XCTAssertEqual(carried["licenseKey"] as? String, "HB1.a.b")
        XCTAssertEqual(carried["darkTheme"] as? String, "nord")
        XCTAssertEqual(carried["workspaces"] as? Data, workspaces)
        XCTAssertEqual(carried["zoom"] as? Double, 0.9)
        XCTAssertEqual(carried.count, 5)

        // Once only: what changes under the old identifier afterwards doesn't come over.
        XCTAssertNil(AppIdentity.carriedOver(["darkTheme": "dracula", "spaceBelow": true], into: carried))

        // A fresh install has nothing to bring, and is marked so it doesn't look again.
        let fresh = AppIdentity.carriedOver([:], into: [:])
        XCTAssertEqual(fresh?.count, 1)
        XCTAssertEqual(fresh?["HBCarriedOver"] as? Bool, true)
        XCTAssertNil(AppIdentity.carriedOver(old, into: fresh ?? [:]))
    }

    func testMermaidFlow() {
        let diagram = MermaidDiagram.parse("""
        flowchart LR
          MD[".md file"] --> G((Hashbrown))
          G --> H[Headings]
          G -->|math| M[LaTeX]
        """)
        guard case .flow(let direction, let nodes, let edges) = diagram.kind else {
            return XCTFail("expected flow")
        }
        XCTAssertEqual(direction, .LR)
        XCTAssertTrue(nodes.contains { $0.id == "G" && $0.shape == .circle })
        XCTAssertTrue(edges.contains { $0.label == "math" && $0.to == "M" })
    }

    /// The label written inside the arrow, as Mermaid allows (the audit's `B -- yes --> C` became a node "yes --> C").
    func testMermaidLabelsInsideArrows() {
        guard case .flow(_, let nodes, let edges) = MermaidDiagram.parse("flowchart TD\nB -- yes --> C[Reload]\nB -. maybe .-> D\nB == sure ==> E\nB -- plain --- F").kind else {
            return XCTFail("expected flow")
        }
        XCTAssertEqual(nodes.map(\.id), ["B", "C", "D", "E", "F"])
        XCTAssertEqual(nodes[1].label, "Reload")
        XCTAssertEqual(edges.map { "\($0.from)>\($0.to) \($0.label ?? "") \($0.dashed) \($0.arrow)" },
                       ["B>C yes false true", "B>D maybe true true", "B>E sure false true", "B>F plain false false"])
    }

    /// A JSON key isn't coloured as a string (Fable F9, F38: keys and strings one colour in Synthwave '84), in every
    /// theme: its colour is clearly another.
    func testJSONKeysHaveTheirOwnColour() {
        let text = "{\"name\" : \"value\", \"list\": [\"a:b\", \"c\"]}"
        let characters = Array(text)
        let spans = Highlighter.highlight(text, language: "json").filter { [.key, .string].contains($0.kind) }
        XCTAssertEqual(spans.map { "\($0.kind) \(String(characters[$0.start..<$0.end]))" },
                       ["key \"name\"", "string \"value\"", "key \"list\"", "string \"a:b\"", "string \"c\""])
        func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
            guard let a = a.usingColorSpace(.sRGB), let b = b.usingColorSpace(.sRGB) else { return 0 }
            return abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent)
        }
        let alike = HBTheme.all.filter { distance($0.color(for: .key), $0.color(for: .string)) < 0.25 }.map { "\($0.id) \($0.isDark ? "dark" : "light")" }
        XCTAssertEqual(alike, [], "themes whose keys look like their strings")
        let faint = HBTheme.all.filter { HBTheme.contrast($0.keyColor, $0.codeBackground) < 4.5 }.map { "\($0.id) \($0.isDark ? "dark" : "light")" }
        XCTAssertEqual(faint, [], "themes whose keys don't read at AA on the code background")
    }

    /// JSON's folds (Fable F9: 9,000 fields with no folding): each object or array that spans lines, nested ones
    /// too, hiding its inner lines and closing line; and where each line starts, for the line numbers.
    func testJSONFolds() {
        let text = "{\n  \"name\": \"x{\",\n  \"tags\": [\n    \"a\",\n    {\n      \"b\": []\n    }\n  ],\n  \"none\": {}\n}\n"
        let folds = JSONFolds.find(in: text)
        XCTAssertEqual(folds.map { "\($0.openLine)-\($0.closeLine) \($0.closing)" }, ["0-9 }", "2-7 ],", "4-6 }"])
        let ns = text as NSString
        XCTAssertEqual(folds.first { $0.openLine == 2 }.map { ns.substring(with: $0.hidden) }, "    \"a\",\n    {\n      \"b\": []\n    }\n  ],\n")
        XCTAssertEqual(JSONFolds.lineStarts(in: "a\nbc\r\nd"), [0, 2, 6])
        XCTAssertEqual(JSONFolds.find(in: "[1, 2]"), [], "a one-line array has nothing to fold")
    }

    /// Where broken JSON stops being JSON, and why (Fable F9: the audit's broken.json showed its text and "0 fields", no
    /// error): the line and column, counted in characters, and the parser's words without its own place.
    func testJSONProblemSaysWhere() {
        let broken = FilePrep.jsonProblem(#"{"name": "hashbrown", "tags": ["md", "json",], oops}"#)
        XCTAssertEqual(broken, JSONProblem(line: 1, column: 48, message: "No string key for value in object"))
        XCTAssertEqual(FilePrep.jsonProblem("{\n  \"é\": 1,\n  \"b\": tru\n}")?.line, 3)
        XCTAssertEqual(FilePrep.jsonProblem("{\n  \"é\": 1,\n  \"b\": tru\n}")?.column, 8, "the t of tru")
        XCTAssertEqual(FilePrep.jsonProblem("\u{FEFF}[1, ")?.column, 5, "the end, after four characters: a byte-order mark isn't a column")
        XCTAssertNil(FilePrep.jsonProblem("{\"ok\": [1, 2]}"))
    }

    /// A display integral's limits sit at the top and bottom of its sign, and a display sum's above and below it (Fable
    /// F26: `\int_0^1` showed both as a tiny stack beside the sign's foot, reading as 0 to the power 1).
    func testDisplayLimitsSitAtTheSignsEnds() {
        /// The rows (from the top) holding ink at or right of `column` pixels, and the image's height, at 2x.
        func ink(_ latex: String, from column: Int = 0, to end: Int = .max) -> (top: Int, bottom: Int, height: Int)? {
            guard let cg = MathRenderer.image(latex: latex, fontSize: 20, color: .black, display: true).cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            let rep = NSBitmapImageRep(cgImage: cg)
            let rows = (0..<rep.pixelsHigh).filter { y in (column..<min(end, rep.pixelsWide)).contains { (rep.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.3 } }
            return rows.first.map { ($0, rows.last ?? $0, rep.pixelsHigh) }
        }
        // Where the sign's own ink ends, a pixel on.
        let alone = MathRenderer.image(latex: "\\int", fontSize: 20, color: .black, display: true).cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init)
        let sign = 2 + (alone.map { rep in (0..<rep.pixelsWide).last { x in (0..<rep.pixelsHigh).contains { (rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.1 } } ?? 0 } ?? 0)
        guard let whole = ink("\\int_0^1"), let signInk = ink("\\int_0^1", to: sign * 2 / 3), let upper = ink("\\int^1", from: sign), let lower = ink("\\int_0", from: sign) else {
            return XCTFail("the integrals draw")
        }
        XCTAssertTrue(signInk.bottom - signInk.top > whole.height / 2, "the sign is most of the formula's height: \(signInk), \(whole)")
        XCTAssertTrue(upper.top < upper.height / 4 && lower.bottom > lower.height * 3 / 4,
                      "the upper limit at the sign's top, the lower at its foot: \(upper), \(lower)")
        // Both: `_0^1` is two limits, not a 0 with a 1 over it.
        guard let both = ink("\\int_0^1", from: sign) else { return XCTFail("the integral draws") }
        XCTAssertTrue(both.top < both.height / 4 && both.bottom > both.height * 3 / 4, "with both limits, the same: \(both)")
        guard let sum = ink("\\sum_{i=1}^{n} i"), let sign2 = ink("\\sum") else { return XCTFail("the sums draw") }
        XCTAssertTrue(sum.height > sign2.height * 3 / 2, "a display sum's limits go above and below it: \(sum) against \(sign2)")
    }

    /// A picture Quick Look can't read (the owner's README: its icon and screenshot were empty frames there, while the
    /// window drew them) is a box saying so, as big as the HTML asks; outside Quick Look a missing one shows its alt
    /// text as before.
    func testQuickLookSaysWhenItCantShowAPicture() {
        let text = "<p align=\"center\"><img src=\"icons/missing.png\" alt=\"\" width=\"96\" height=\"96\"></p>\n\n![The chart](docs/gone.png)\n"
        let folder = FileManager.default.temporaryDirectory
        let preview = PDFExporter.document(prepared: FilePrep.prepare(data: Data(text.utf8), filename: "README.md"), baseURL: folder, quickLook: true).page(at: 0)?.string ?? ""
        // The 96-point box wraps the words, so the PDF's text has a line break in them.
        XCTAssertEqual(preview.components(separatedBy: "Not available in").count - 1, 2, preview)
        XCTAssertTrue(preview.contains("The chart") && !preview.contains("icons/missing.png"), preview)
        let exported = PDFExporter.document(text: text, filename: "README.md", baseURL: folder).page(at: 0)?.string ?? ""
        XCTAssertTrue(exported.contains("The chart") && exported.contains("icons/missing.png") && !exported.contains("Quick Look"), exported)
    }

    /// Quick Look (the PDF) draws a diagram as the window does, not its source (Astra F21): its words are the nodes'
    /// and edges' labels, kept as text, and none of the arrows' syntax.
    func testPDFDrawsDiagrams() {
        let pdf = PDFExporter.document(text: "Before.\n\n```mermaid\nflowchart LR\n    A[Agent writes report] --> B{Changed?}\n    B -- yes --> C[Reload in Hashbrown]\n```\n\nAfter.\n", filename: "d.md")
        let text = pdf.page(at: 0)?.string ?? ""
        XCTAssertTrue(text.contains("Agent writes report") && text.contains("Reload in Hashbrown") && text.contains("yes") && text.contains("After."), text)
        XCTAssertFalse(text.contains("-->") || text.contains("flowchart") || text.contains("{Changed?}"), text)
    }

    /// A chain of arrows on one line is an edge for each (`A --> B --> C` drew one node "First floor] --> C[Roof").
    func testMermaidChainsOfArrows() {
        guard case .flow(_, let nodes, let edges) = MermaidDiagram.parse("flowchart BT\nA[Ground] --> B[First floor] -->|up| C[Roof]\nC -.-> D[\"Sky --> space\"]").kind else {
            return XCTFail("expected flow")
        }
        XCTAssertEqual(nodes.map { "\($0.id) \($0.label)" }, ["A Ground", "B First floor", "C Roof", "D \"Sky --> space\""])
        XCTAssertEqual(edges.map { "\($0.from)>\($0.to) \($0.label ?? "")" }, ["A>B ", "B>C up", "C>D "])
    }

    /// A flowchart's layout (Fable F5, Astra F18): every node in the chart and none on another, in the order the arrows
    /// go whichever way the chart runs, as wide as its label up to a limit and then wrapped; a way back around a cycle
    /// crossing no node; every edge label in place and on no node; a forward edge ending on its destination's edge.
    func testFlowchartLayout() {
        // 7 points a character, wrapped at the width, 16 a line.
        func measure(_ text: String, _ width: CGFloat, _ edge: Bool) -> CGSize {
            let wide = CGFloat(text.count) * 7
            return CGSize(width: min(wide, width), height: 16 * max(1, (wide / width).rounded(.up)))
        }
        func layout(_ source: String) -> (MermaidLayout, [MermaidDiagram.Edge])? {
            guard case .flow(let direction, let nodes, let edges) = MermaidDiagram.parse(source).kind else { return nil }
            return (MermaidLayout(direction: direction, nodes: nodes, edges: edges, scale: 1, measure: measure), edges)
        }
        /// Whether a segment passes through a rectangle's inside, sampled every point or so.
        func crosses(_ a: CGPoint, _ b: CGPoint, _ rect: CGRect) -> Bool {
            let steps = max(Int(hypot(b.x - a.x, b.y - a.y)), 1)
            return (0...steps).contains { step in
                let t = CGFloat(step) / CGFloat(steps)
                return rect.insetBy(dx: 1, dy: 1).contains(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        let audit = "flowchart LR\n A[Agent writes report] --> B{Changed?}\n B -- yes --> C[Reload in Hashbrown]\n B -- no --> D((Idle))\n C --> E[Review diff]\n E --> A"
        guard let (chart, edges) = layout(audit) else { return XCTFail("expected flow") }
        let bounds = CGRect(origin: .zero, size: chart.size).insetBy(dx: -0.5, dy: -0.5)
        let frames = chart.frames
        XCTAssertEqual(frames.count, 5)
        XCTAssertTrue(frames.values.allSatisfy { bounds.contains($0) }, "every node inside the chart")
        let pairs = frames.values.flatMap { a in frames.values.map { (a, $0) } }.filter { $0.0 != $0.1 }
        XCTAssertFalse(pairs.contains { $0.0.intersects($0.1) }, "no node over another")
        let x = { (id: String) in frames[id]?.minX ?? -1 }
        XCTAssertTrue(x("A") < x("B") && x("B") < x("C") && x("C") < x("E") && x("B") < x("D"), "ranks follow the arrows")
        XCTAssertEqual(frames["C"]?.width ?? 0, CGFloat("Reload in Hashbrown".count) * 7 + 24, accuracy: 0.5, "a node as wide as its label")
        for (edge, route) in zip(edges, chart.routes) {
            XCTAssertTrue(route.points.allSatisfy { bounds.contains($0) }, "\(edge.from)>\(edge.to) inside the chart")
            if let label = route.label {
                XCTAssertTrue(bounds.contains(label) && !frames.values.contains { $0.intersects(label) }, "\(edge.label ?? "") on no node")
            }
            // Every node but its own two ends, and those only at their edges.
            let others = frames.filter { $0.key != edge.from && $0.key != edge.to }.values
            let segments = zip(route.points, route.points.dropFirst())
            XCTAssertFalse(segments.contains { a, b in others.contains { crosses(a, b, $0) } }, "\(edge.from)>\(edge.to) crosses no other node")
            if let a = frames[edge.from], let b = frames[edge.to] {
                XCTAssertFalse(segments.dropFirst().contains { crosses($0, $1, a) } || segments.dropLast().contains { crosses($0, $1, b) },
                               "\(edge.from)>\(edge.to) leaves its source and reaches its destination from outside")
            }
        }
        XCTAssertEqual(chart.routes.map(\.back), [false, false, false, false, true], "E → A is the way back")
        XCTAssertEqual(edges.compactMap(\.label), ["yes", "no"])
        XCTAssertTrue(zip(edges, chart.routes).allSatisfy { $0.label == nil || $1.label != nil }, "each label has its place")

        // Each direction: A before B along it, the edge ending on B's near side.
        for (direction, before) in [("TD", { (a: CGRect, b: CGRect) in a.maxY <= b.minY }), ("BT", { $0.minY >= $1.maxY }),
                                    ("LR", { $0.maxX <= $1.minX }), ("RL", { $0.minX >= $1.maxX })] {
            guard let (chart, _) = layout("flowchart \(direction)\nA-->B"), let a = chart.frames["A"], let b = chart.frames["B"],
                  let end = chart.routes.first?.points.last else { return XCTFail(direction) }
            XCTAssertTrue(before(a, b), "\(direction): A before B")
            XCTAssertTrue(b.insetBy(dx: -0.5, dy: -0.5).contains(end) && !b.insetBy(dx: 0.5, dy: 0.5).contains(end), "\(direction): the edge ends on B's edge")
        }
        // A long label wraps at the limit, and the node grows taller instead.
        guard let (long, _) = layout("flowchart TD\nA[\(String(repeating: "word ", count: 20))]"), let frame = long.frames["A"] else { return XCTFail("long") }
        XCTAssertTrue(frame.width <= 180 && frame.height > 34, "\(frame)")
        // A chain of thousands lays out: the cycle search keeps off the call stack.
        let chain = "flowchart TD\n" + (0..<5000).map { "n\($0) --> n\($0 + 1)" }.joined(separator: "\n") + "\nn5000 --> n0"
        XCTAssertEqual(layout(chain)?.0.routes.filter(\.back).count, 1)
    }

    func testHighlighterAndMath() {
        let spans = Highlighter.highlight("let x = \"hi\" // note", language: "swift")
        XCTAssertTrue(spans.contains { $0.kind == .keyword })
        XCTAssertTrue(spans.contains { $0.kind == .string })
        XCTAssertTrue(spans.contains { $0.kind == .comment })
        let image = MathRenderer.image(latex: "E = mc^2", fontSize: 18, color: .black, display: true)
        XCTAssertGreaterThan(image.size.width, 8)
        let frac = MathRenderer.image(latex: "\\frac{a}{b}", fontSize: 18, color: .black, display: false)
        XCTAssertGreaterThan(frac.size.height, 8)
    }

    /// A number is coloured whole: its sign, its fraction and its exponent. `1e10` used to be a coloured 1
    /// and a plain e10.
    func testANumberIsColouredWhole() {
        func coloured(_ text: String, _ language: String, as kind: HighlightSpan.Kind = .number) -> [String] {
            let characters = Array(text)
            return Highlighter.highlight(text, language: language).filter { $0.kind == kind }.map { String(characters[$0.start..<$0.end]) }
        }
        XCTAssertEqual(coloured(#"{"sci": 1e10, "neg": -1.5E-7, "plus": 1E+10, "frac": 0.1000, "int": 12, "zero": -0, "text": "1e10 stays text", "em": 2}"#, "json"),
                       ["1e10", "-1.5E-7", "1E+10", "0.1000", "12", "-0", "2"])
        XCTAssertEqual(coloured("[6.02e23, 1.7976931348623157e308, 9007199254740993]", "json"), ["6.02e23", "1.7976931348623157e308", "9007199254740993"])
        // An e that no digits follow isn't an exponent: a unit, a word, a sign with nothing after it.
        XCTAssertEqual(coloured("width: 2em; size: 3e; odd: 4e+; x: 5else", "css"), ["2", "3", "4", "5"])
        XCTAssertEqual(coloured("let n = 1_000.5e3 + 2e-3", "swift"), ["1_000.5e3", "2e-3"])
        // JSON's three words are coloured too, as YAML's are.
        XCTAssertEqual(coloured(#"{"a": true, "b": false, "c": null, "d": "true"}"#, "json", as: .keyword), ["true", "false", "null"])
    }

    func testPDFHasPages() {
        let doc = PDFExporter.document(text: "# Title\n\nHello **there**.\n\n| A | B |\n| --- | --- |\n| 1 | 2 |\n\n$$x^2$$\n", filename: "note.md")
        XCTAssertGreaterThan(doc.pageCount, 0)
    }

    func testFindDoesNotExplodeOnLargeSkip() {
        let text = String(repeating: "a", count: 1000)
        XCTAssertTrue(Highlighter.highlight(text, language: "swift").isEmpty)
        XCTAssertTrue(Highlighter.highlight("let a = 1", language: "swift").contains { $0.kind == .keyword })
    }

    func testSavingKeepsUntouchedBlocksVerbatim() {
        let source = "# Title\n\nKeep field_name as is.\n\n|a|b|\n|---|---|\n| 1 | `x` |\n\nEdit me.\n"
        var document = MDDocument.parse(source)
        XCTAssertEqual(MarkdownSerializer.serializeDocument(document), source)
        let last = document.blocks.count - 1
        document.blocks[last] = .paragraph(id: document.blocks[last].id, inlines: [.text("Edited_here _now")])
        let saved = MarkdownSerializer.serializeDocument(document)
        XCTAssertEqual(saved, "# Title\n\nKeep field_name as is.\n\n|a|b|\n|---|---|\n| 1 | `x` |\n\nEdited_here \\_now\n")
        guard case .paragraph(_, let inlines)? = MDDocument.parse(saved).blocks.last else { return XCTFail("paragraph") }
        XCTAssertEqual(inlines.plain, "Edited_here _now")
    }

    // MARK: HTML and pictures in links

    func testAnImageCanBeALinksText() {
        let inlines = InlineParser.parse("See [![thumb alt](thumbs/a.jpg)](full/a.png) and [plain [nested] text](b.md).")
        XCTAssertEqual(inlines, [
            .text("See "), .link(text: [.image(alt: "thumb alt", url: "thumbs/a.jpg")], url: "full/a.png"),
            .text(" and "), .link(text: [.text("plain "), .verbatim("["), .text("nested] text")], url: "b.md"), .text(".")
        ])
        // A bracket that never closes is kept as written, and the link after it is still a link.
        XCTAssertEqual(InlineParser.parse("[a [b](c.md)"), [.verbatim("["), .text("a "), .link(text: [.text("b")], url: "c.md")])
        let cell = "| [![One](t/1.jpg)](1.png) | [![Two](t/2.jpg)](2.png) |\n| --- | --- |\n| a | b |\n"
        guard case .table(_, _, let header, _)? = MDDocument.parse(cell).blocks.first else { return XCTFail("table") }
        XCTAssertEqual(header.map(\.inlines), [[.link(text: [.image(alt: "One", url: "t/1.jpg")], url: "1.png")], [.link(text: [.image(alt: "Two", url: "t/2.jpg")], url: "2.png")]])
        // Written back, the linked image is as it was, and so is a bracket in a link's text.
        let written = MarkdownSerializer.serialize([.paragraph(id: UUID(), inlines: inlines)])
        XCTAssertEqual(written, "See [![thumb alt](thumbs/a.jpg)](full/a.png) and [plain [nested] text](b.md).")
        XCTAssertEqual(InlineParser.parse(written), inlines)
    }

    func testHTMLBlocksAreFoundAsCommonMarkFindsThem() {
        func kinds(_ text: String) -> [String] { MDDocument.parse(text).blocks.map(\.kindName) }
        // A block element's tag starts HTML, even straight after a paragraph's line, and a blank line ends it.
        XCTAssertEqual(kinds("Text\n<p align=\"center\">Centered</p>\n\nMore\n"), ["paragraph", "html", "paragraph"])
        XCTAssertEqual(kinds("<table>\n  <tr><td>a</td></tr>\n</table>\n\n## Next\n"), ["html", "heading"])
        // A comment runs to its end, blank lines and all; so does <pre>.
        XCTAssertEqual(kinds("<!-- a\n\nb -->\n\nText\n"), ["html", "paragraph"])
        XCTAssertEqual(kinds("<pre>\nline\n\nline\n</pre>\nText\n"), ["html", "paragraph"])
        // A line that opens with a tag from inside text starts HTML too, but can't cut into a paragraph.
        XCTAssertEqual(kinds("<a href=\"a.png\"><img src=\"a.png\"></a>\n\nText\n"), ["html", "paragraph"])
        XCTAssertEqual(kinds("Text\n<b>still the paragraph</b>\n"), ["paragraph"])
        // Not tags: an address in angle brackets, a less-than sign, a generic.
        XCTAssertEqual(kinds("<https://example.com>\n\n<ada@example.com>\n\n< 3 apples\n\n<3\n"), ["paragraph", "paragraph", "paragraph", "paragraph"])
        // Inside a quote as well.
        guard case .quote(_, let inner)? = MDDocument.parse("> <p align=\"center\">x</p>\n").blocks.first else { return XCTFail("quote") }
        XCTAssertEqual(inner.map(\.kindName), ["html"])
    }

    func testHTMLIsReadIntoWhatThePageDraws() {
        let header = """
        <h1 align="center">
          <picture>
            <source media="(prefers-color-scheme: dark)" srcset="img/dark@2x.png 2x">
            <img alt="Board" src="img/light@2x.png" width="640" height="160">
          </picture>
        </h1>
        """
        XCTAssertEqual(HTMLContent.flow(header), [
            .pictures([HTMLPicture(source: "img/light@2x.png", dark: "img/dark@2x.png", alt: "Board", width: .points(640), height: .points(160))], align: .center)
        ])
        let links = """
        <p align="center">
          <a href="https://example.com/download"><strong>Download</strong></a> &middot;
          <a href="docs/"><b>Docs</b></a>
        </p>
        """
        XCTAssertEqual(HTMLContent.flow(links), [.text(runs: [
            HTMLRun(text: "Download", bold: true, link: "https://example.com/download"), HTMLRun(text: " · "),
            HTMLRun(text: "Docs", bold: true, link: "docs/")
        ], align: .center, heading: 0)])
        let table = """
        <table>
          <tr>
            <td width="33%" valign="top"><a href="full.png"><img src="thumb.jpg" alt="Shot" width="100%"></a><br><b>Menu bar</b> keeps it close</td>
            <th>Second</th>
          </tr>
        </table>
        """
        guard case .table(let rows, nil)? = HTMLContent.flow(table).first, rows.count == 1, rows[0].count == 2 else { return XCTFail("table") }
        XCTAssertEqual(rows[0][0].width, .percent(33))
        XCTAssertTrue(rows[0][0].top)
        XCTAssertEqual(rows[0][0].flow, [
            .pictures([HTMLPicture(source: "thumb.jpg", alt: "Shot", width: .percent(100), link: "full.png")], align: nil),
            .text(runs: [HTMLRun(text: "Menu bar", bold: true), HTMLRun(text: " keeps it close")], align: nil, heading: 0)
        ])
        XCTAssertTrue(rows[0][1].header)
        // A line of tags from inside text: what's between them is still Markdown, as GitHub reads it.
        XCTAssertEqual(HTMLContent.flow("<b>Note:</b> see **this** and [that](that.md)"), [.text(runs: [
            HTMLRun(text: "Note:", bold: true), HTMLRun(text: " see "), HTMLRun(text: "this", bold: true), HTMLRun(text: " and "), HTMLRun(text: "that", link: "that.md")
        ], align: nil, heading: 0)])
        // Inside a block element it isn't.
        XCTAssertEqual(HTMLContent.flow("<p>plain **stars**<br>second<sup>1</sup> line</p>"), [.text(runs: [
            HTMLRun(text: "plain **stars**"), .lineBreak, HTMLRun(text: "second"), HTMLRun(text: "1", script: 1), HTMLRun(text: " line")
        ], align: nil, heading: 0)])
        // A Markdown table with a picture in a cell is drawn as HTML's tables are; one of text isn't.
        func cell(_ markdown: String) -> MDCell { MDCell(inlines: InlineParser.parse(markdown)) }
        XCTAssertNil(HTMLContent.pictured(align: [.left], header: [cell("Name")], rows: [[cell("[text](a.md)")]]))
        guard case .table(let pictured, nil)? = HTMLContent.pictured(align: [.left, .center], header: [cell("Shot"), cell("What")],
                                                                    rows: [[cell("[![Alt](t.jpg)](full.png)"), cell("**Bold** words")]]) else { return XCTFail("pictured") }
        XCTAssertEqual(pictured[0].map(\.flow), [[.text(runs: [HTMLRun(text: "Shot", bold: true)], align: nil, heading: 0)],
                                                 [.text(runs: [HTMLRun(text: "What", bold: true)], align: .center, heading: 0)]])
        XCTAssertEqual(pictured[1][0].flow, [.pictures([HTMLPicture(source: "t.jpg", alt: "Alt", link: "full.png")], align: nil)])
        XCTAssertEqual(pictured[1][1].flow, [.text(runs: [HTMLRun(text: "Bold", bold: true), HTMLRun(text: " words")], align: .center, heading: 0)])
        // <details> holds what it folds away, blank lines and Markdown included, down to its close.
        let folding = "Before.\n\n<details>\n<summary>Set up</summary>\n\nRun **this** first:\n\n- one\n- [two](two.md)\n\n```sh\nmake\n```\n\n</details>\n\nAfter.\n"
        let folded = MDDocument.parse(folding)
        XCTAssertEqual(folded.blocks.map(\.kindName), ["paragraph", "html", "paragraph"])
        XCTAssertEqual(MarkdownSerializer.serializeDocument(folded), folding)
        guard case .html(_, let foldedSource) = folded.blocks[1], case .details(let title, let inside, false)? = HTMLContent.flow(foldedSource).first else { return XCTFail("folding") }
        XCTAssertEqual(title.map(\.text), ["Set up"])
        XCTAssertEqual(inside, [
            .text(runs: [HTMLRun(text: "Run "), HTMLRun(text: "this", bold: true), HTMLRun(text: " first:")], align: nil, heading: 0),
            .list(items: [[.text(runs: [HTMLRun(text: "one")], align: nil, heading: 0)], [.text(runs: [HTMLRun(text: "two", link: "two.md")], align: nil, heading: 0)]], ordered: false),
            .code("make")
        ])
        // One that's never closed ends at the blank line, as any HTML does, and takes nothing with it.
        XCTAssertEqual(MDDocument.parse("<details>\n<summary>Open</summary>\n\nStill a paragraph.\n\n## And a heading\n").blocks.map(\.kindName), ["html", "paragraph", "heading"])
        guard case .details(let summary, let body, false)? = HTMLContent.flow("<details>\n<summary>More</summary>\n<p>Hidden</p>\n</details>").first else { return XCTFail("details") }
        XCTAssertEqual(summary.map(\.text), ["More"])
        XCTAssertEqual(HTMLContent.plain(body), "Hidden")
        XCTAssertEqual(HTMLContent.flow("<!-- only a comment -->"), [])
    }

    func testHTMLThatHasNoPlaceOnAPageIsLeftOut() {
        let flow = HTMLContent.flow("""
        <div>
          <script>alert("x")</script><style>p { color: red }</style><iframe src="https://example.com"></iframe>
          <p onclick="run()">Kept <a href="javascript:run()">not a link</a> <a href="mailto:ada@example.com">mail</a> <img src="data:image/png;base64,AAAA" alt="dropped"> <img src="ok.png" alt="kept"></p>
          <form><input value="typed"><button>Send</button></form>
        </div>
        """)
        let plain = HTMLContent.plain(flow)
        XCTAssertFalse(plain.contains("alert") || plain.contains("color") || plain.contains("typed") || plain.contains("Send"), plain)
        let links = HTMLContent.links(flow)
        XCTAssertEqual(links.map(\.target), ["mailto:ada@example.com", "ok.png"])
        XCTAssertTrue(plain.contains("not a link"))
    }

    func testHTMLTagsInASentenceAreKeptAsWritten() {
        // Each tag is a piece of its own, exactly as typed; the words between are ordinary text.
        XCTAssertEqual(InlineParser.parse("Press <kbd>⌘</kbd> + <KBD class=\"k\">K</KBD>, then<br/>wait <!-- long --> here."), [
            .text("Press "), .html("<kbd>"), .text("⌘"), .html("</kbd>"), .text(" + "), .html("<KBD class=\"k\">"), .text("K"), .html("</KBD>"),
            .text(", then"), .html("<br/>"), .text("wait "), .html("<!-- long -->"), .text(" here.")
        ])
        // Not tags: a generic, a comparison, a name HTML doesn't have for text, a tag left out for safety, code.
        for text in ["an Array<String> of T", "if a < b > c", "a <T> here", "a <div> in words", "no <script>alert(1)</script> runs", "open <b and no end"] {
            XCTAssertEqual(InlineParser.parse(text), [.text(text)], text)
        }
        XCTAssertEqual(InlineParser.parse("`<b>` and <https://example.com>"), [.code("<b>"), .text(" and "), .link(text: [.text("https://example.com")], url: "https://example.com")])
        // Written back byte for byte, unusual spacing, capitals, quotes and underscores included, and after
        // the words beside a tag change.
        for text in ["Press <kbd>K</kbd> to go", "one<br>two<BR />three", "See <a href=\"notes_on_x.md\"  title='a > b'>the *notes*</a>.",
                     "Icon <img src=\"img/a_b_c.png\" width=20 alt=\"a*b\"> inline", "H<sub>2</sub>O and x<sup>2</sup>", "**<kbd>K</kbd> bold**"] {
            let inlines = InlineParser.parse(text)
            XCTAssertTrue(inlines.contains { if case .html = $0 { return true } else { return false } } || text.hasPrefix("**"), text)
            XCTAssertEqual(MarkdownSerializer.serializeInlines(inlines), text)
            let document = MDDocument.parse("Intro \(text) outro.\n\n- item \(text)\n\n## Title \(text)\n\n| a | b |\n| --- | --- |\n| \(text.replacingOccurrences(of: "|", with: "")) | x |\n")
            XCTAssertEqual(document.blocks.map(\.kindName), ["paragraph", "list", "heading", "table"], text)
            var edited = document
            guard case .paragraph(let id, let first) = edited.blocks[0] else { return XCTFail("paragraph") }
            edited.blocks[0] = .paragraph(id: id, inlines: [.text("Changed. ")] + first)
            XCTAssertEqual(MarkdownSerializer.serializeDocument(edited), "Changed. " + MarkdownSerializer.serializeDocument(document), text)
        }
        // A title has the words, not the tags.
        XCTAssertEqual(InlineParser.parse("Press <kbd>K</kbd>").plain, "Press K")
        // A page of them (none of the seven READMEs has a tag inside a sentence): saved as opened, and an edit
        // to any one block changes that block's lines and no others.
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/inline-html.md")
        guard let source = try? String(contentsOf: file, encoding: .utf8) else { return XCTFail("no fixture at \(file.path)") }
        let document = MDDocument.parse(source)
        XCTAssertEqual(MarkdownSerializer.serializeDocument(document), source)
        XCTAssertEqual(document.blocks.map(\.kindName), ["heading", "paragraph", "list", "quote", "table", "paragraph", "paragraph", "paragraph"])
        for (index, block) in document.blocks.enumerated() {
            var edited = document
            switch block {
            case .heading(let id, let level, let inlines): edited.blocks[index] = .heading(id: id, level: level, inlines: inlines + [.text(" Edited.")])
            case .paragraph(let id, let inlines): edited.blocks[index] = .paragraph(id: id, inlines: inlines + [.text(" Edited.")])
            default: continue
            }
            let before = source.components(separatedBy: "\n")
            let after = MarkdownSerializer.serializeDocument(edited).components(separatedBy: "\n")
            let changed = zip(before, after).filter { $0 != $1 }
            XCTAssertTrue(before.count == after.count && changed.count == 1 && changed[0].1 == changed[0].0 + " Edited.", "block \(index): \(changed)")
        }
    }

    func testHTMLTagsInASentenceSayWhatTheyDo() {
        var state = InlineTagState()
        func take(_ raw: String) -> InlineTagState.Effect { InlineTag(raw).map { state.take($0) } ?? .none }
        XCTAssertNil(InlineTag("<div>"))
        XCTAssertNil(InlineTag("<kbd>K"))
        XCTAssertEqual(take("<b>"), .none)
        XCTAssertEqual(take("<A HREF=\"docs/a.md\">"), .none)
        XCTAssertTrue(state.bold && !state.italic && state.link == "docs/a.md" && state.depth == 2)
        XCTAssertEqual(take("<br>"), .lineBreak)
        XCTAssertEqual(take("<img src=\"a.png\" alt=\"A\" width=\"20\">"), .picture(HTMLPicture(source: "a.png", alt: "A", width: .points(20), link: "docs/a.md")))
        // Closing the outer one closes what was left open inside it.
        XCTAssertEqual(take("</b>"), .none)
        XCTAssertTrue(!state.bold && state.link == nil && state.depth == 0)
        _ = take("<sub>"); XCTAssertEqual(state.script, -1); _ = take("</sub>")
        _ = take("<kbd>"); XCTAssertTrue(state.key); _ = take("</kbd>")
        _ = take("<u>"); XCTAssertTrue(state.underline); _ = take("</u>")
        _ = take("<del>"); XCTAssertTrue(state.strike); _ = take("</del>")
        _ = take("<span/>"); XCTAssertEqual(state.depth, 0)
        // An address a link mustn't have isn't one here either.
        XCTAssertNil(InlineTag("<a href=\"javascript:run()\">")?.attributes["href"])
        XCTAssertNil(InlineTag("<img src=\"file:///etc/passwd\">")?.attributes["src"])
        // Quick Look and PDF draw the words, styled, and never the tags.
        let pdf = PDFExporter.document(text: "Press <kbd>K</kbd> then<br>H<sub>2</sub>O is <b>wet</b>.\n", filename: "a.md", baseURL: nil)
        let text = pdf.string ?? ""
        XCTAssertTrue(text.contains("Press K then") && text.contains("O is wet."), text)
        XCTAssertFalse(text.contains("<") || text.contains("kbd"), text)
        // Markdown drawn the way HTML is (inside a folding section) gets the tags' effects.
        XCTAssertEqual(HTMLContent.flow("<details>\n<summary>Keys</summary>\n\nPress <kbd>K</kbd> or <a href=\"k.md\">read</a><br>more\n\n</details>"), [
            .details(summary: [HTMLRun(text: "Keys")], body: [.text(runs: [
                HTMLRun(text: "Press "), HTMLRun(text: "K", key: true), HTMLRun(text: " or "), HTMLRun(text: "read", link: "k.md"), .lineBreak, HTMLRun(text: "more")
            ], align: nil, heading: 0)], open: false)
        ])
        // Check Links follows them.
        let links = LinkCheck.links(in: MDDocument.parse("See <a href=\"gone.md\">the <b>notes</b></a> and <img src=\"shot.png\" alt=\"Shot\"> here.\n"))
        XCTAssertEqual(links, [DocumentLink(text: "the notes", target: "gone.md", block: 0, image: false), DocumentLink(text: "Shot", target: "shot.png", block: 0, image: true)])
    }

    // MARK: HTML that's deep, broken or out to mislead (the second review)

    /// On a thread with a small stack, as Quick Look's and the exporter's can be.
    private func onSmallStack<T: Sendable>(_ work: @escaping @Sendable () -> T) -> T? {
        let box = SmallStackResult()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.value = work()
            done.signal()
        }
        thread.stackSize = 512 * 1024
        thread.start()
        return done.wait(timeout: .now() + 60) == .success ? box.value as? T : nil
    }

    func testDeepHTMLIsDrawnNotCrashedOn() {
        // 1,100 nested <div>s used to end the process (signal 11) in whatever opened the file.
        for (open, close) in [("<div>", "</div>"), ("<blockquote>", "</blockquote>"), ("<ul><li>", "</li></ul>"), ("<table><tr><td>", "</td></tr></table>"), ("<b>", "</b>")] {
            let deep = String(repeating: open, count: 5_000) + "bottom" + String(repeating: close, count: 5_000)
            let plain = onSmallStack { HTMLContent.plain(HTMLContent.flow(deep)) }
            XCTAssertEqual(plain?.contains("bottom"), true, open)
        }
        let document = String(repeating: "<div>", count: 5_000) + "bottom\n"
        XCTAssertEqual(onSmallStack { MarkdownSerializer.serializeDocument(MDDocument.parse(document)) }, document)
        XCTAssertNotNil(onSmallStack { PDFExporter.document(text: document, filename: "deep.md", baseURL: nil).pageCount })
        // Folding sections whose Markdown holds another, written as entities, stop being read after a few.
        var nested = "bottom"
        for _ in 0..<12 {
            nested = "<details>\n<summary>s</summary>\n\n" + nested + "\n\n</details>"
            nested = nested.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        }
        let folded = "<details>\n<summary>top</summary>\n\n" + nested + "\n\n</details>"
        XCTAssertEqual(onSmallStack { HTMLContent.plain(HTMLContent.flow(folded)).contains("bottom") }, true)
        // What READMEs nest (a table of linked pictures inside a centered block) is far inside the limit.
        XCTAssertEqual(HTMLContent.links(HTMLContent.flow("<div align=\"center\"><table><tbody><tr><td><p><a href=\"a.md\"><picture><img src=\"a.png\"></picture></a></p></td></tr></tbody></table></div>")).map(\.target), ["a.md", "a.png"])
    }

    func testBrokenHTMLIsReadOnce() {
        // 20,000 of these took 139 seconds: each `<` read to the end of the text for a quote that never closes.
        let cases = [
            String(repeating: "<img src=\"", count: 20_000),
            String(repeating: "<a x='", count: 20_000),
            String(repeating: "<a ", count: 20_000) + "x=\">\"",
            String(repeating: "<!x ", count: 20_000),
            String(repeating: "<a b=\"", count: 20_000) + ">"
        ]
        for broken in cases {
            let started = Date()
            let nodes = HTMLParser.parse(broken)
            XCTAssertLessThan(Date().timeIntervalSince(started), 5, String(broken.prefix(12)))
            XCTAssertFalse(nodes.isEmpty)
        }
        // What was read before is read the same: an unclosed quote leaves its `<` as text, and the tag after it stands.
        XCTAssertEqual(HTMLParser.parse("a <b title=\"x>y <i>z</i>"), [.text("a <b title=\"x>y "), .element(name: "i", attributes: [:], children: [.text("z")])])
        XCTAssertEqual(HTMLParser.parse("<a title=\"x <b> y"), [.text("<a title=\"x "), .element(name: "b", attributes: [:], children: [.text(" y")])])
        XCTAssertEqual(HTMLParser.parse("<p title='a>b'>t</p><!-- open"), [.element(name: "p", attributes: ["title": "a>b"], children: [.text("t")])])
    }

    func testACodeSampleInAFoldingSectionIsItsText() {
        let source = "<details>\n<summary>Code</summary>\n\n```html\n</details>\n<b>&amp;</b>\n```\n\nStill inside.\n\n</details>\n\nAfter.\n"
        let document = MDDocument.parse(source)
        XCTAssertEqual(document.blocks.map(\.kindName), ["html", "paragraph"])
        XCTAssertEqual(MarkdownSerializer.serializeDocument(document), source)
        guard case .html(_, let html) = document.blocks[0], case .details(_, let body, false)? = HTMLContent.flow(html).first else { return XCTFail("details") }
        XCTAssertEqual(HTMLContent.flow(html).count, 1)
        XCTAssertEqual(body, [.code("</details>\n<b>&amp;</b>"), .text(runs: [HTMLRun(text: "Still inside.")], align: nil, heading: 0)])
        // A fence that never closes doesn't hold the section open to the end of the file.
        XCTAssertEqual(MDDocument.parse("<details>\n<summary>s</summary>\n\n```\ncode\n\n</details>\n\nAfter.\n").blocks.first?.kindName, "html")
        XCTAssertEqual(MDDocument.parse("<details>\n\n~~~\n</details>\n~~~\n\n</details>\n\nAfter.\n").blocks.map(\.kindName), ["html", "paragraph"])
    }

    func testMarkdownLinksInsideHTMLKeepToSafeAddresses() {
        func links(_ html: String) -> [String] { HTMLContent.links(HTMLContent.flow(html)).map(\.target) }
        XCTAssertEqual(links("<b>[x](file:///etc/passwd)</b> [y](javascript:run()) [z](https://example.com) [w](notes.md) ![p](data:image/png;base64,AA) ![q](q.png)"), ["https://example.com", "notes.md", "q.png"])
        XCTAssertTrue(HTMLContent.plain(HTMLContent.flow("<b>[x](file:///etc/passwd)</b>")).contains("x"))
        XCTAssertEqual(links("<details>\n<summary>s</summary>\n\n[x](file:///etc/passwd) and [ok](ok.md)\n\n</details>"), ["ok.md"])
        // A tab, a line end or a null inside the scheme doesn't hide it.
        for href in ["javascript&#9;:run()", "java&#10;script:run()", "java&#0;script:run()", " JAVASCRIPT:run()", "java\tscript:run()"] {
            XCTAssertEqual(links("<p><a href=\"\(href)\">x</a></p>"), [], href)
        }
        XCTAssertEqual(links("<p><a href=\"docs/a b.md\">x</a> <a href=\"#top\">y</a></p>"), ["docs/a b.md", "#top"])
    }

    // MARK: The third review

    /// What's left out with everything inside it (svg, noscript, forms) is left out however deep it sits: past
    /// the depth where nesting stops, its tag used to be skipped and its contents drawn.
    func testWhatIsLeftOutIsLeftOutAtAnyDepth() {
        let hidden = "<svg><img src=\"https://example.com/x.png\" alt=\"pix\"></svg><noscript>secret<img src=\"n.png\"></noscript><form>typed<button>Send</button></form><p>AFTER</p>"
        for depth in [1, 31, 32, 33, 34, 60] {
            let flow = HTMLContent.flow(String(repeating: "<div>", count: depth) + hidden + String(repeating: "</div>", count: depth))
            let plain = HTMLContent.plain(flow)
            XCTAssertEqual(HTMLContent.links(flow).map(\.target), [], "\(depth) deep")
            XCTAssertFalse(plain.contains("secret") || plain.contains("pix") || plain.contains("typed") || plain.contains("Send"), "\(depth) deep: \(plain)")
            XCTAssertTrue(plain.contains("AFTER"), "\(depth) deep: \(plain)")
        }
        // One left open closes where its parent does, as it does nearer the top: what follows the parent shows.
        let open = HTMLContent.plain(HTMLContent.flow(String(repeating: "<div>", count: 40) + "<svg>inside<img src=\"a.png\" alt=\"pic\">" + String(repeating: "</div>", count: 40) + "<p>AFTER</p>"))
        XCTAssertTrue(open.contains("AFTER") && !open.contains("inside") && !open.contains("pic"), open)
        // And a pile of them is no deeper than any other pile.
        let pile = String(repeating: "<div>", count: 40) + String(repeating: "<svg>", count: 5_000) + "inside" + String(repeating: "</svg>", count: 5_000) + "shown"
        XCTAssertEqual(onSmallStack { HTMLContent.plain(HTMLContent.flow(pile)) }, "shown")
    }

    /// A folding section ends at its own close tag: not at those characters in a sentence's code, on an
    /// indented line, or in a code sample whose fence is longer than, or different from, a fence inside it.
    func testAFoldingSectionEndsOnlyAtItsOwnCloseTag() {
        let open = "<details>\n<summary>Code</summary>\n\n"
        let close = "\n\nStill inside.\n\n</details>\n\nAfter.\n"
        let insides = [
            "in a sentence's code": "The closer is `</details>` here.",
            "on an indented line": "Indented code:\n\n    </details>",
            "in a sample with a longer fence": "````markdown\n```html\n</details>\n```\n````",
            "after a line that only looks like a closing fence": "```\n``` still in the sample\n</details>\n```",
            "in a tilde sample holding a backtick fence": "~~~\n```\n</details>\n```\n~~~",
            "in a sentence that names both tags": "Wrap it in `<details>` and `</details>`."
        ]
        for (label, inside) in insides {
            let source = open + inside + close
            let document = MDDocument.parse(source)
            XCTAssertEqual(document.blocks.map(\.kindName), ["html", "paragraph"], label)
            XCTAssertEqual(MarkdownSerializer.serializeDocument(document), source, label)
            guard case .html(_, let html)? = document.blocks.first, case .details(_, let body, false)? = HTMLContent.flow(html).first else { XCTFail(label); continue }
            XCTAssertTrue(HTMLContent.plain(body).contains("Still inside."), "\(label): \(HTMLContent.plain(body))")
        }
        // What already held still does: a section on one line, one inside another, and tags written in capitals.
        func kinds(_ text: String) -> [String] { MDDocument.parse(text).blocks.map(\.kindName) }
        XCTAssertEqual(kinds("<details><summary>a</summary>b</details>\n\nAfter.\n"), ["html", "paragraph"])
        XCTAssertEqual(kinds("<details>\n<summary>a</summary>\n\n<details>\n<summary>b</summary>\n\nInner.\n\n</details>\n\nOuter.\n\n</details>\n\nAfter.\n"), ["html", "paragraph"])
        XCTAssertEqual(kinds("<DETAILS>\n<SUMMARY>a</SUMMARY>\n\nText.\n\n</DETAILS>\n\nAfter.\n"), ["html", "paragraph"])
        XCTAssertEqual(kinds("<details>\n<summary>a</summary>\n\n<table><tr><td>x</td></tr></table></details>\n\nAfter.\n"), ["html", "paragraph"])
        XCTAssertEqual(kinds("<details>\n<summary>a</summary>\n\nA sentence, then the close.</details>\n\nAfter.\n"), ["html", "paragraph"])
        // One that's never closed still ends at the blank line, with or without a fence left open in it.
        XCTAssertEqual(kinds("<details>\n<summary>a</summary>\n\nText with `</details>` in code only.\n\nAfter.\n"), ["html", "paragraph", "paragraph"])
    }

    // MARK: The fourth review, one test for each input that failed

    /// What's drawn and what's linked from `html` put `depth` `<div>`s deep.
    private func drawn(_ html: String, depth: Int) -> (plain: String, targets: [String]) {
        let flow = HTMLContent.flow(String(repeating: "<div>", count: depth) + html + String(repeating: "</div>", count: depth))
        return (HTMLContent.plain(flow), HTMLContent.links(flow).map(\.target))
    }

    /// A folding section holding `inside`, then a paragraph: the kinds of block read, and whether "Still inside."
    /// is in the section. Saved as written, whatever it's read as.
    private func folding(_ inside: String, file: StaticString = #filePath, line: UInt = #line) -> (kinds: [String], held: Bool) {
        let source = "<details>\n<summary>Code</summary>\n\n" + inside + "\n\nStill inside.\n\n</details>\n\nAfter.\n"
        let document = MDDocument.parse(source)
        XCTAssertEqual(MarkdownSerializer.serializeDocument(document), source, file: file, line: line)
        guard case .html(_, let html)? = document.blocks.first, case .details(_, let body, _)? = HTMLContent.flow(html).first else { return (document.blocks.map(\.kindName), false) }
        return (document.blocks.map(\.kindName), HTMLContent.plain(body).contains("Still inside."))
    }

    /// Finding 1: a left-out tag inside another of its own name, past the depth where nesting stops. The inner
    /// one's close used to finish the outer one, and the outer one's tail (a picture, a word) was drawn.
    func testALeftOutTagInsideItsOwnKindIsLeftOutWhole() {
        for depth in [1, 30, 31, 32, 40] {
            for name in ["svg", "noscript", "form"] {
                let read = drawn("<\(name)><\(name)><img src=\"https://example.com/in.png\" alt=\"in\">secret</\(name)><img src=\"https://example.com/out.png\" alt=\"out\">LEAKED</\(name)><p>AFTER</p>", depth: depth)
                XCTAssertEqual(read.targets, [], "\(name), \(depth) deep")
                XCTAssertEqual(read.plain, "AFTER", "\(name), \(depth) deep")
            }
        }
        // The same for the other names that are left out whole.
        for name in ["math", "canvas", "video", "audio", "template", "dialog", "object"] {
            let read = drawn("<\(name)>a<\(name)>b</\(name)>c<img src=\"https://example.com/x.png\"></\(name)><p>AFTER</p>", depth: 40)
            XCTAssertEqual(read.targets, [], name)
            XCTAssertEqual(read.plain, "AFTER", name)
        }
    }

    /// The same fault by another road, found while fixing it: an ordinary tag skipped inside a left-out one.
    /// Its close used to finish the `<div>` around them both, and the rest of the left-out tag was drawn.
    func testAnOrdinaryTagInsideALeftOutOneDoesntEndIt() {
        for depth in [1, 31, 32, 33, 40] {
            let read = drawn("<svg><div>in</div><img src=\"https://example.com/out.png\" alt=\"out\">LEAKED</svg><p>AFTER</p>", depth: depth)
            XCTAssertEqual(read.targets, [], "\(depth) deep")
            XCTAssertEqual(read.plain, "AFTER", "\(depth) deep")
        }
        // Past the limit each close ends its own tag: the words outside the left-out tags show, in order (run
        // together, since the tags that would set them apart are the ones skipped), and the words inside don't.
        let read = drawn("<div>one<svg>a<div>b</div>c</svg>two</div><p>three<noscript><p>d</p>e</noscript></p><div><div>four</div>five</div>", depth: 40)
        XCTAssertEqual(read.plain, "onetwothreefourfive")
        // And a great many skipped tags, each with words of its own, are read in good time.
        let started = Date()
        let many = String(repeating: "<div>", count: 40) + String(repeating: "<span>x ", count: 20_000)
        XCTAssertTrue(HTMLContent.plain(HTMLContent.flow(many)).hasPrefix("x x x"))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    /// Finding 2: a code span opened with two backticks, at the end of a line.
    func testACodeSpanOfTwoBackticksDoesntEndAFoldingSection() {
        // As the review prints it, with a full stop after the span, this already held; the span has to be the
        // last thing on the line to have ended the section.
        for inside in ["The closer is ``</details>``", "The closer is ``</details>``."] {
            let read = folding(inside)
            XCTAssertEqual(read.kinds, ["html", "paragraph"], inside)
            XCTAssertTrue(read.held, inside)
        }
    }

    /// Finding 2, its other shape: four backticks. (Its third, a line of HTML with the span in its middle, was
    /// pinned here as staying open. GitHub ends the section there: see the test of GitHub's own answers.)
    func testACodeSpanOfAnyLengthDoesntEndAFoldingSection() {
        for inside in ["The closer is ````</details>````", "Both: ``<details>`` and ```</details>```", "A lone ` and then ``</details>`` in a span"] {
            let read = folding(inside)
            XCTAssertEqual(read.kinds, ["html", "paragraph"], inside)
            XCTAssertTrue(read.held, inside)
        }
        // A backtick with no partner is only a backtick: the close after it is the section's.
        XCTAssertEqual(MDDocument.parse("<details>\n<summary>a</summary>\n\nA lone ` here.</details>\n\nAfter.\n").blocks.map(\.kindName), ["html", "paragraph"])
    }

    /// Finding 3: a comment on its own line that names the close tag.
    func testACommentNamingTheCloseTagDoesntEndAFoldingSection() {
        let read = folding("<!-- the close tag is </details> -->")
        XCTAssertEqual(read.kinds, ["html", "paragraph"])
        XCTAssertTrue(read.held)
    }

    /// Finding 3, the other way: a comment that names the opening tag, which made the section look unclosed.
    func testACommentNamingTheOpeningTagDoesntHoldAFoldingSectionOpen() {
        let read = folding("<!-- see <details> below -->")
        XCTAssertEqual(read.kinds, ["html", "paragraph"])
        XCTAssertTrue(read.held)
        // A comment over several lines, and one after other HTML on its line.
        for inside in ["<!-- the close tag\nis </details>\nhere -->", "<p>x</p> <!-- </details> -->"] {
            let more = folding(inside)
            XCTAssertEqual(more.kinds, ["html", "paragraph"], inside)
            XCTAssertTrue(more.held, inside)
        }
    }

    /// Where a folding section ends is where GitHub ends it. Each case here was put to GitHub's own renderer
    /// (`gh api markdown`, mode gfm, 2026-11-12) inside `<details>…</details>` with "Still inside." after it;
    /// `inside` is whether that paragraph came out inside the section. GitHub reads blocks first: a line of
    /// HTML is raw, and only a paragraph has code spans.
    func testFoldingSectionsEndWhereGitHubEndsThem() {
        let cases: [(name: String, text: String, inside: Bool)] = [
            // Lines of HTML are raw: backticks mean nothing on them, and a comment ends at its first -->.
            ("a code span that would cross a line holding the close tag", "The closer is ``\n</details>\n``.", false),
            ("a comment left open, then --> in backticks", "<!--\nthe marker is `-->` here\n</details>\n\nStill waiting.\n\n-->", false),
            ("a comment with --> in backticks, then the close tag", "<!-- the marker is `-->` and </details> stays -->", false),
            ("a line of HTML with the close tag in double backticks", "<p>The closer is ``</details>`` here.</p>", false),
            ("a line of HTML with the close tag in backticks", "<p>The closer is `</details>` here.</p>", false),
            ("a paragraph, then a line of HTML with the close tag in backticks", "Use `x` here.\n<p>and ``</details>`` there</p>", false),
            ("a block of HTML that runs on over a line of text", "<div>\nThe closer is `</details>` here.\n</div>", false),
            ("a close tag with a space before its end", "</details >", false),
            ("a comment naming the close tag", "<!-- the close tag is </details> -->", true),
            ("a comment naming the opening tag", "<!-- see <details> below -->", true),
            ("a comment over three lines", "<!-- the close tag\nis </details>\nhere -->", true),
            ("a comment after other HTML on its line", "<p>x</p> <!-- </details> -->", true),
            // A paragraph: code spans shield, also across its lines; any other tag counts, wherever it is.
            ("code spans in a sentence", "The closer is `</details>` here, and ``</details>`` at the end: ``</details>``", true),
            ("a code span across a paragraph's lines", "The closer is ``\nsee </details> here\n``.", true),
            ("a line that opens with a tag from inside text", "<kbd>K</kbd> closes with `</details>` in code", true),
            ("a comment in a sentence", "Some text <!-- </details> --> and more.", true),
            ("a sentence that ends with the close tag", "A sentence, then the close.</details>", false),
            ("the close tag in the middle of a sentence", "Say </details> and go on.", false),
            ("a quote's line", "> quoted </details>", false),
            ("a list item", "- item </details>", false),
            ("a backtick with no partner, then the close tag", "A lone ` here.</details>", false),
            // A table's cells shield what's in them.
            ("a table's cell", "| a |\n| --- |\n| c </details> |", true),
            ("the end of a table's row", "| a | b |\n| --- | --- |\n| c | d |</details>", true),
            // Code samples.
            ("a line indented as code", "\n    </details>", true),
            ("a sample with a longer fence", "````markdown\n```html\n</details>\n```\n````", true),
            ("a line that only looks like a closing fence", "```\n``` still in the sample\n</details>\n```", true)
        ]
        XCTAssertEqual(cases.count, 26)
        for item in cases {
            let read = folding(item.text)
            XCTAssertEqual(read.held, item.inside, item.name)
            if item.inside { XCTAssertEqual(read.kinds, ["html", "paragraph"], item.name) }
        }
    }

    /// Looking for a section's real tags reads a paragraph once, whatever it's full of.
    func testAFoldingSectionOfBrokenLinksIsReadOnce() {
        for unit in ["![", "[a](", "[a](x (", "[a](x \"", "<a b=\"", "<a b='x' ", "\\<", "</details ", "<details "] {
            let source = "<details>\n<summary>Code</summary>\n\n" + String(repeating: unit, count: 50_000) + "\n\nStill inside.\n\n</details>\n\nAfter.\n"
            let started = Date()
            let document = MDDocument.parse(source)
            XCTAssertLessThan(Date().timeIntervalSince(started), 5, unit)
            XCTAssertEqual(MarkdownSerializer.serializeDocument(document), source, unit)
        }
    }

    /// The sixth review: the letters `<details` and `</details` aren't a tag by themselves. GitHub's answers
    /// (`gh api markdown`, mode `gfm`, 2026-11-12) to 34 more cases: whether "Still inside." stays in the section.
    func testOnlyRealTagsOpenAndCloseAFoldingSection() {
        let cases: [(name: String, text: String, inside: Bool)] = [
            // In a paragraph a tag is one only as Markdown reads it.
            ("a close tag after a backslash", "Say \\</details> and go on.", true),
            ("an opening tag after a backslash", "Say \\<details> and go on.", true),
            ("a close tag after two backslashes", "Say \\\\</details> and go on.", false),
            ("a close tag with no end", "See </details and go on.", true),
            ("a heading that stops before the end of the tag", "# Title </details", true),
            ("a longer name that closes", "Say </detailsing> and go on.", true),
            ("a longer name that opens", "Say <detailsing> and go on.", true),
            ("a close tag with an attribute", "Say </details id=\"x\"> and go on.", true),
            ("a close tag with a slash", "Say </details/> and go on.", true),
            ("a close tag over two lines", "Say </details\n> and go on.", true),
            ("an opening tag with no end", "See <details in the docs.", true),
            ("another tag's attribute holding the close tag", "Say <span title=\"</details>\">x</span> and go on.", true),
            ("an opening tag with an attribute, closed on its line", "Say <details open> and </details> go on.", true),
            // A link's and a picture's address and title, and a picture's description, hold no tags.
            ("a link's address", "See [docs](https://example.com/</details>) and go on.", true),
            ("a link's address holding the opening tag", "See [docs](https://example.com/<details>) and go on.", true),
            ("a picture's address", "See ![x](https://example.com/</details>) after", true),
            ("a picture's description", "See ![a </details> b](https://example.com/x.png) after", true),
            ("a link's title", "See [docs](https://example.com/a \"title </details>\") and go on.", true),
            ("a link's title in single quotes", "See [docs](https://example.com/a 'title </details>') and go on.", true),
            ("a link's definition", "[docs][id]\n\n[id]: https://example.com/</details>", true),
            ("a link's definition with a title", "[docs][id]\n\n[id]: https://example.com/a \"title </details>\"", true),
            ("a link's text", "See [a </details> b](https://example.com) go.", false),
            ("an address in angle brackets that isn't one", "See [docs](<https://example.com/a b</details>>) and go on.", false),
            ("brackets, a space, then parentheses", "See [docs] (</details>) and go on.", false),
            ("what looks like a definition, after text", "Some text\n[id]: https://example.com/</details>", false),
            // A line of HTML is read as HTML: a tag runs to its >, and a backslash is only a character.
            ("a line of HTML: a close tag with an attribute", "</details id=\"x\">", false),
            ("a line of HTML: a close tag that runs on to the next >", "<p>See </details and go on.</p>", false),
            ("a line of HTML: a close tag with a slash", "<p>x</details/></p>", false),
            ("a line of HTML: a close tag after a backslash", "<p>Say \\</details> here.</p>", false),
            ("a line of HTML: a longer name that closes", "<p>Say </detailsing> here.</p>", true),
            ("a line of HTML: a longer name that opens", "<p>Say <detailsing> here.</p>", true),
            ("a line of HTML: an attribute holding the close tag", "<p title=\"</details>\">x</p>", true)
        ]
        XCTAssertEqual(cases.count, 32)
        for item in cases {
            let read = folding(item.text)
            XCTAssertEqual(read.held, item.inside, item.name)
            if item.inside { XCTAssertEqual(read.kinds.last, "paragraph", item.name) }
        }
        // The other two: an opening tag nobody closes takes the section's own close, and GitHub leaves
        // "After." inside it too. Here the block ends at its first blank line, as any section never closed does.
        for inside in ["Say <details/> and go on.", "<p>See <details in the docs.</p>"] {
            let source = "<details>\n<summary>Code</summary>\n\n" + inside + "\n\nStill inside.\n\n</details>\n\nAfter.\n"
            let document = MDDocument.parse(source)
            XCTAssertEqual(MarkdownSerializer.serializeDocument(document), source, inside)
            guard case .html(_, let html)? = document.blocks.first else { return XCTFail(inside) }
            XCTAssertEqual(html, "<details>\n<summary>Code</summary>", inside)
        }
    }

    /// What the fourth review found holding, so it goes on holding, where GitHub holds it too. Two lines of
    /// that list went the other way once GitHub was asked: a close in the middle of a sentence does end the
    /// section, and one at the end of a table's row doesn't. Both are in the test above.
    func testWhatHeldInTheFourthReviewStillHolds() {
        // A line of text that ends with the close tag ends the section there.
        for inside in ["The tag is </details>", "> quoted </details>", "- item </details>"] {
            let read = folding(inside)
            XCTAssertEqual(read.kinds, ["html", "paragraph", "html", "paragraph"], inside)
            XCTAssertFalse(read.held, inside)
        }
        // A close inside a table's cell doesn't, and a Markdown table inside a section is inside it.
        for inside in ["| a |\n| --- |\n| c </details> |", "| a | b |\n| --- | --- |\n| c | d |"] {
            let read = folding(inside)
            XCTAssertEqual(read.kinds, ["html", "paragraph"], inside)
            XCTAssertTrue(read.held, inside)
        }
        // Tags with attributes, in capitals, or with a space or more before the `>`.
        for (open, close) in [("<details open class=\"x\">", "</DETAILS>"), ("<DETAILS>", "</details >"), ("<details>", "</details id=\"x\">")] {
            let source = "\(open)\n<summary>a</summary>\n\nStill inside.\n\n\(close)\n\nAfter.\n"
            XCTAssertEqual(MDDocument.parse(source).blocks.map(\.kindName), ["html", "paragraph"], close)
        }
        // Left-out tags of different names, one in the other; and each of the other names on its own, 40 deep.
        // (Script, style and iframe hold text to their first close tag, as in a browser: no tags to nest.)
        XCTAssertEqual(drawn("<svg>a<noscript>b</noscript>c</svg><p>AFTER</p>", depth: 40).plain, "AFTER")
        for name in ["math", "canvas", "video", "audio", "template", "dialog", "object", "iframe", "script", "style"] {
            let read = drawn("<\(name)>a<img src=\"https://example.com/x.png\"></\(name)><p>AFTER</p>", depth: 40)
            XCTAssertEqual(read.targets, [], name)
            XCTAssertEqual(read.plain, "AFTER", name)
        }
    }

    /// Finding 4: two closes at the end of one line of text close two sections, as they did before.
    func testTwoClosesAtTheEndOfALineOfTextCloseTwoSections() {
        let source = "<details>\n<summary>Out</summary>\n\n<details>\n<summary>In</summary>\n\nINNER.\n\nboth.</details></details>\n\nOUTER.\n\nAFTER.\n"
        let document = MDDocument.parse(source)
        XCTAssertEqual(document.blocks.map(\.kindName), ["html", "paragraph", "paragraph"])
        XCTAssertEqual(MarkdownSerializer.serializeDocument(document), source)
        guard case .html(_, let html)? = document.blocks.first else { return XCTFail("no section") }
        XCTAssertTrue(html.contains("INNER.") && html.hasSuffix("both.</details></details>"), html)
        // One close at the end of a line inside two sections closes one, and the outer one runs on.
        XCTAssertEqual(MDDocument.parse("<details>\n<summary>Out</summary>\n\n<details>\n<summary>In</summary>\n\nINNER.</details>\n\nOUTER.\n\n</details>\n\nAFTER.\n").blocks.map(\.kindName), ["html", "paragraph"])
    }

    /// The READMEs written for the other apps: saving one as opened changes nothing, and an edit to one
    /// Markdown paragraph changes that paragraph's lines and no others, however much HTML sits around it.
    func testREADMEsWithHTMLSaveByteForByte() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/readmes")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "md" }
        XCTAssertEqual(files.count, 7)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            var document = MDDocument.parse(source)
            XCTAssertEqual(MarkdownSerializer.serializeDocument(document), source, file.lastPathComponent)
            XCTAssertTrue(document.blocks.contains { $0.kindName == "html" }, file.lastPathComponent)
            guard let edit = document.blocks.lastIndex(where: { $0.kindName == "paragraph" }),
                  case .paragraph(let id, let inlines) = document.blocks[edit] else { return XCTFail("no paragraph in \(file.lastPathComponent)") }
            document.blocks[edit] = .paragraph(id: id, inlines: inlines + [.text(" Edited.")])
            let before = source.components(separatedBy: "\n")
            let after = MarkdownSerializer.serializeDocument(document).components(separatedBy: "\n")
            XCTAssertEqual(before.count, after.count, file.lastPathComponent)
            let changed = zip(before, after).filter { $0 != $1 }
            XCTAssertEqual(changed.count, 1, "\(file.lastPathComponent): \(changed)")
            XCTAssertTrue(changed.allSatisfy { !$0.0.contains("<") && $0.1.hasSuffix(" Edited.") }, "\(file.lastPathComponent): \(changed)")
        }
    }

    func testSnakeCaseIsNotItalic() {
        let inlines = InlineParser.parse("in field_valve_specifications_table and _real_")
        XCTAssertEqual(inlines.plain, "in field_valve_specifications_table and real")
        XCTAssertTrue(inlines.contains { if case .emphasis = $0 { return true } else { return false } })
    }

    func testTableColumnWidths() {
        XCTAssertEqual(HBMetrics.columnWidths(natural: [50, 100], minimum: [40, 60], available: 400), [50, 100])
        let squeezed = HBMetrics.columnWidths(natural: [60, 300, 300], minimum: [60, 100, 140], available: 460)
        XCTAssertEqual(squeezed.reduce(0, +), 460, accuracy: 0.01)
        XCTAssertEqual(squeezed[0], 60, accuracy: 0.01)
        XCTAssertTrue(squeezed[1] >= 100 && squeezed[2] >= 140)
        XCTAssertEqual(HBMetrics.columnWidths(natural: [300, 300], minimum: [200, 200], available: 200).reduce(0, +), 200, accuracy: 0.01)
    }

    func testLegacyEncodingsDecode() {
        XCTAssertEqual(FilePrep.decode(Data([0x43, 0x61, 0x66, 0xE9])), "Café")
        XCTAssertEqual(FilePrep.decode(Data([0xFF, 0xFE, 0x68, 0x00, 0x69, 0x00])), "hi")
        XCTAssertEqual(FilePrep.decode(Data("naïve".utf8)), "naïve")
    }

    func testColumnFloor() {
        XCTAssertEqual(HBMetrics.pageMargin(width: 1200), 64)
        XCTAssertEqual(HBMetrics.pageMargin(width: 640), 64)
        XCTAssertEqual(HBMetrics.pageMargin(width: 240), 16)
        XCTAssertEqual(HBMetrics.pageMargin(width: 100), 16)
        XCTAssertTrue((16...64).contains(HBMetrics.pageMargin(width: 520)) && HBMetrics.pageMargin(width: 520) < 64)
        XCTAssertEqual(HBMetrics.columnFloor(natural: 110, zoom: 1), 110)
        XCTAssertEqual(HBMetrics.columnFloor(natural: 360, zoom: 1), 120)
        XCTAssertEqual(HBMetrics.columnFloor(natural: 720, zoom: 2), 240)
    }

    func testTextSearch() {
        XCTAssertEqual(TextSearch.ranges(of: "callis", in: "Callis Family · callis.com"), [NSRange(location: 0, length: 6), NSRange(location: 16, length: 6)])
        XCTAssertEqual(TextSearch.ranges(of: "aa", in: "aaa").count, 1, "matches don't overlap")
        XCTAssertEqual(TextSearch.ranges(of: "x", in: "🥔x"), [NSRange(location: 2, length: 1)], "ranges are UTF-16")
        XCTAssertEqual(TextSearch.ranges(of: "", in: "anything"), [])
    }

    /// B8.8: the Markdown pane colours Markdown's own marks.
    func testMarkdownSourceColours() {
        let text = "# Title\r\n* item with `code`, a [link](x.md) and **bold**\r\n12. twelve\r\n> quoted snake_case\r\n```swift\r\nlet a = 1\r\n```\r\n"
        let spans = Highlighter.highlight(text, language: "markdown")
        let characters = Array(text)
        func kinds(of words: String) -> Set<HighlightSpan.Kind> {
            guard let start = text.range(of: words).map({ text.distance(from: text.startIndex, to: $0.lowerBound) }) else { return [] }
            let end = start + words.count
            return Set(spans.filter { $0.start < end && $0.end > start }.map(\.kind))
        }
        XCTAssertEqual(kinds(of: "# Title"), [.keyword])
        XCTAssertEqual(kinds(of: "* "), [.type], "a bullet is a marker, not an emphasis mark")
        XCTAssertEqual(kinds(of: "`code`"), [.string])
        XCTAssertEqual(kinds(of: "(x.md)"), [.number])
        XCTAssertEqual(kinds(of: "**"), [.comment])
        XCTAssertEqual(kinds(of: "12."), [.type])
        XCTAssertEqual(kinds(of: ">"), [.type])
        XCTAssertEqual(kinds(of: "snake_case"), [], "an underscore inside a word isn't a mark")
        XCTAssertEqual(kinds(of: "let a = 1"), [.string], "code between fences")
        XCTAssertEqual(kinds(of: "item with"), [], "the words themselves keep the text's colour")
        XCTAssertTrue(spans.allSatisfy { $0.end <= characters.count })
    }

    /// B8.5: a light page's code and diagram boxes are never lighter than the page (Doom 64's were near-white on
    /// grey), and every theme's table lines stand off the page at 1.4:1 at least (GitHub's were 1.28, Everforest's 1.21).
    func testThemeBoxesAndTableLines() {
        func lightness(_ color: NSColor) -> CGFloat { HBTheme.contrast(color, .black) }
        let lighterBoxes = HBTheme.all.filter { !$0.isDark && lightness($0.codeBackground) > lightness($0.paper) + 0.001 }.map(\.id)
        XCTAssertEqual(lighterBoxes, [], "light themes whose code boxes are lighter than the page")
        XCTAssertTrue(HBTheme.all.allSatisfy { $0.diagramFill == $0.codeBackground })
        let faint = HBTheme.all.filter { HBTheme.contrast($0.tableLine, $0.paper) < 1.4 }.map { "\($0.id) \($0.isDark ? "dark" : "light")" }
        XCTAssertEqual(faint, [], "themes whose table lines are fainter than 1.4:1 on the page")
    }

    /// B7.1: `hashbrown outline` gives every heading the line it starts on, from the parser, not from a search
    /// for its words (which missed titles with code or styles, and found titles quoted earlier in prose).
    func testOutlineLinesComeFromTheParser() {
        let text = """
        ---
        title: x
        ---

        # Report

        Result, 20:50 EST was mentioned here first.

        ## Result, 20:50 EST

        ## Use `swift test` *now*

        Setext title
        ------------

        ## Repeated

        ## Repeated

        > ## Quoted heading

        ```
        # not a heading
        ```

        ### Last
        """
        let entries = HeadingOutline.entries(text)
        XCTAssertEqual(entries.map(\.title), ["Report", "Result, 20:50 EST", "Use swift test now", "Setext title", "Repeated", "Repeated", "Last"])
        XCTAssertEqual(entries.map(\.line), [5, 9, 11, 13, 16, 18, 26])
        XCTAssertEqual(entries.map(\.level), [1, 2, 2, 2, 2, 2, 3])
        XCTAssertEqual(entries.map(\.anchor), ["report", "result-2050-est", "use-swift-test-now", "setext-title", "repeated", "repeated-1", "last"])
        let windows = "\u{feff}" + text.replacingOccurrences(of: "\n", with: "\r\n")
        XCTAssertEqual(HeadingOutline.entries(windows).map(\.line), [5, 9, 11, 13, 16, 18, 26], "Windows line endings and a byte order mark")
    }

    func testContentsUseTheSameAnchorsAsTheOutlineAndLinkChecker() throws {
        let text = "# Guide\n\n> ## Notes\n\n## Notes\n\n## Notes-1\n\n## Notes\n"
        let document = MDDocument.parse(text)
        XCTAssertEqual(HeadingOutline.entries(text).map(\.anchor), ["guide", "notes-1", "notes-1-1", "notes-2"])
        let list = try XCTUnwrap(HeadingOutline.contents(in: document))
        let links = LinkCheck.links(in: MDDocument(blocks: [list]))
        XCTAssertEqual(links.map(\.target), ["#notes-1", "#notes-1-1", "#notes-2"])
        XCTAssertEqual(LinkCheck.anchors(in: document), ["guide", "notes", "notes-1", "notes-1-1", "notes-2"])
        XCTAssertNil(HeadingOutline.contents(in: MDDocument.parse("No headings here.\n")))
    }

    /// B7.5: GFM footnotes: references and definitions are read, written back as they were, and exported.
    func testFootnotes() {
        let text = "A claim[^1] and another[^note].\n\n[^1]: The first source.\n\n[^note]: A *named* one.\n\nNot notes: [^ spaced], [^] and a[^1]: inside.\n"
        let blocks = MDDocument.parse(text).blocks
        func inlines(_ index: Int) -> [MDInline] {
            if case .paragraph(_, let inlines) = blocks[index] { return inlines }
            return []
        }
        XCTAssertEqual(inlines(0), [.text("A claim"), .footnote(label: "1", definition: false), .text(" and another"),
                                    .footnote(label: "note", definition: false), .text(".")])
        XCTAssertEqual(inlines(1), [.footnote(label: "1", definition: true), .text(" The first source.")])
        XCTAssertEqual(inlines(2).first, .footnote(label: "note", definition: true))
        XCTAssertEqual(inlines(3).filter { if case .footnote(_, true) = $0 { return true }; return false }, [],
                       "only a label opening its paragraph defines a footnote")
        XCTAssertFalse(inlines(3).contains(.footnote(label: " spaced", definition: false)))
        XCTAssertEqual(MarkdownSerializer.serialize(Array(blocks.prefix(3))).trimmingCharacters(in: .newlines), text.components(separatedBy: "\n\nNot notes")[0],
                       "references and definitions are written back as they were, from the blocks alone")
        XCTAssertEqual(MarkdownSerializer.serializeDocument(MDDocument.parse(text)), text, "and the file comes back byte for byte")
        let pdf = PDFExporter.document(text: text, filename: "notes.md", baseURL: nil).page(at: 0)?.string ?? ""
        XCTAssertTrue(pdf.contains("The first source") && !pdf.contains("[^1]") && !pdf.contains("[^note]"), pdf)
    }

    /// M5: reference-style links. `[text][label]`, `[text][]` and `[text]` link by a definition anywhere on the
    /// page, before or after them; the definitions stay as written; saving writes references back as references.
    /// GitHub's answers (`gh api markdown`, 2026-12-22): brackets in an address count while they pair up.
    func testAnAddressCanHoldBrackets() {
        for (source, address) in [("[a](https://e.com/S_(p)) end", "https://e.com/S_(p)"), ("[a](https://e.com/S_(p)/x) end", "https://e.com/S_(p)/x"),
                                  ("[a](https://e.com/S_(a_(b))) end", "https://e.com/S_(a_(b))"), ("[a](https://e.com/x \"title (one\") end", "https://e.com/x"),
                                  ("[a](https://e.com/x) end", "https://e.com/x")] {
            XCTAssertEqual(InlineParser.parse(source), [.link(text: [.text("a")], url: address), .text(" end")], source)
        }
        XCTAssertEqual(InlineParser.parse("([a](x)) end"), [.text("("), .link(text: [.text("a")], url: "x"), .text(") end")])
        XCTAssertEqual(InlineParser.parse("![a](S_(p).png) end"), [.image(alt: "a", url: "S_(p).png"), .text(" end")])

        let pictures = "![a](<S_(p.png>)\n\nText ![b](<S_p).png>) end."
        let document = MDDocument.parse(pictures)
        XCTAssertEqual(LinkCheck.links(in: document).map(\.target), ["S_(p.png", "S_p).png"])
        XCTAssertEqual(MarkdownSerializer.serialize(document.blocks), pictures)
    }

    /// GitHub's answers again: a plain address keeps a bracket that closes one of its own, and no other.
    func testAPlainAddressCanHoldBrackets() {
        for (source, address, rest) in [("https://e.com/F_(m) end", "https://e.com/F_(m)", " end"), ("https://e.com/F_(m). end", "https://e.com/F_(m)", ". end"),
                                        ("https://e.com/F_(m)!", "https://e.com/F_(m)", "!"), ("https://e.com/F_(m)?", "https://e.com/F_(m)", "?"),
                                        ("https://e.com/F_(m)?q=text end", "https://e.com/F_(m)?q=text", " end"),
                                        ("https://e.com/F_(m)) end", "https://e.com/F_(m)", ") end"), ("https://e.com/a_(b)_(c) end", "https://e.com/a_(b)_(c)", " end"),
                                        ("https://e.com/x). more) end", "https://e.com/x", "). more) end"), ("https://e.com/F_(m, end", "https://e.com/F_(m", ", end")] {
            let read = InlineParser.parse(source)
            XCTAssertEqual(read, [.link(text: [.text(address)], url: address), .text(rest)], source)
            XCTAssertEqual(InlineParser.parse(MarkdownSerializer.serializeInlines(read)), read, source)
        }
        XCTAssertEqual(InlineParser.parse("(https://e.com/F_(m)) end"),
                       [.text("("), .link(text: [.text("https://e.com/F_(m)")], url: "https://e.com/F_(m)"), .text(") end")])
    }

    func testCopiedReferenceKeepsUnpairedParenthesesInItsAddress() {
        for address in ["https://source.example/rfc(draft", "https://source.example/rfc)draft"] {
            let source = MDDocument.parse("See [the draft][rfc] for details.\n\n[rfc]: <\(address)>\n")
            let links = LinkCheck.links(in: source)
            XCTAssertEqual(links.map(\.target), [address])

            let copied = MarkdownParser.spellingOutReferences(in: Array(source.blocks.prefix(1)))
            let markdown = MarkdownSerializer.serialize(copied)
            let pasted = MDDocument.parse(markdown)
            XCTAssertEqual(LinkCheck.links(in: pasted), links, markdown)
            XCTAssertEqual(MarkdownSerializer.serialize(pasted.blocks), markdown)
        }
    }

    func testReferenceLinks() {
        let text = """
        See [the docs][Docs], [Sparkle][] and [sparkle] in *a [nested][docs] span*.

        - A list's [item][docs], and [no such][missing] label.

        | Cell |
        | --- |
        | [table][docs] |

        [docs]: https://example.com/docs "The docs"
        [Sparkle]:   <https://sparkle-project.org>

        """
        let document = MDDocument.parse(text)
        let docs = "https://example.com/docs", sparkle = "https://sparkle-project.org"
        XCTAssertEqual(document.definitions, ["docs": docs, "sparkle": sparkle])
        XCTAssertEqual(document.blocks.map(\.kindName), ["paragraph", "list", "table", "paragraph"])
        guard document.blocks.count == 4, case .paragraph(let id, let first) = document.blocks[0],
              case .list(_, _, _, let items) = document.blocks[1], case .table(_, _, _, let rows) = document.blocks[2],
              case .paragraph(_, let definitions) = document.blocks[3] else { return XCTFail(MarkdownDump.structure(document.blocks)) }
        XCTAssertEqual(first, [.text("See "), .reference(text: [.text("the docs")], label: "Docs", url: docs), .text(", "),
                               .reference(text: [.text("Sparkle")], label: "", url: sparkle), .text(" and "),
                               .reference(text: [.text("sparkle")], label: nil, url: sparkle), .text(" in "),
                               .emphasis([.text("a "), .reference(text: [.text("nested")], label: "docs", url: docs), .text(" span")]), .text(".")])
        XCTAssertEqual(items[0].inlines, [.text("A list's "), .reference(text: [.text("item")], label: "docs", url: docs), .text(", and "),
                                          .verbatim("[no such][missing]"), .text(" label.")],
                       "a label nothing defines is kept as written")
        XCTAssertEqual(rows[0][0].inlines, [.reference(text: [.text("table")], label: "docs", url: docs)])
        XCTAssertEqual(definitions, [.definition("[docs]: https://example.com/docs \"The docs\""), .hardBreak, .definition("[Sparkle]:   <https://sparkle-project.org>")])
        XCTAssertEqual(definitions.plain, "\n", "a definition isn't words")
        // Written back as written: the file, the blocks alone, and the file after an edit to the first paragraph.
        XCTAssertEqual(MarkdownSerializer.serializeDocument(document), text)
        XCTAssertEqual(MarkdownSerializer.serialize([document.blocks[0], document.blocks[3]]),
                       text.components(separatedBy: "\n\n")[0] + "\n\n" + text.components(separatedBy: "\n\n")[3].trimmingCharacters(in: .newlines))
        var edited = document
        edited.blocks[0] = .paragraph(id: id, inlines: [.text("Changed. ")] + first)
        XCTAssertEqual(MarkdownSerializer.serializeDocument(edited), "Changed. " + text)
        // The links are checked where they lead, and the PDF has their words, not their labels.
        XCTAssertEqual(LinkCheck.links(in: document).filter { $0.target == docs }.count, 4)
        let pdf = PDFExporter.document(text: text, filename: "references.md", baseURL: nil).page(at: 0)?.string ?? ""
        XCTAssertTrue(pdf.contains("See the docs, Sparkle and sparkle") && !pdf.contains("[Sparkle][]"), pdf)
        // What's typed in a table cell or a callout is read with the page's definitions.
        XCTAssertEqual(InlineParser.parse("[x][Docs]", definitions: document.definitions), [.reference(text: [.text("x")], label: "Docs", url: docs)])
        XCTAssertEqual(InlineParser.parse("[x][Docs]"), [.verbatim("[x][Docs]")])
    }

    /// `hashbrown workspaces` reads the workspaces saved in the app's settings: one saved before the JSON and
    /// HTML switches and hidden folders reads as having none, and settings without any, or unreadable, as none.
    func testSavedWorkspacesAreRead() throws {
        var notes = Workspace()
        notes.name = "Notes"
        notes.folders = [URL(fileURLWithPath: "/tmp/notes"), URL(fileURLWithPath: "/tmp/site")]
        notes.hidden = [URL(fileURLWithPath: "/tmp/site/vendor")]
        notes.pinned = [URL(fileURLWithPath: "/tmp/notes/plan.md"), URL(fileURLWithPath: "/tmp/outside.md")]
        notes.includeJSON = true
        XCTAssertEqual(Workspace.saved(in: ["workspaces": try JSONEncoder().encode([notes])]), [notes])
        let old = Workspace.saved(in: ["workspaces": Data(#"[{"name":"Old","folders":["file:///tmp/old/"]}]"#.utf8)])
        XCTAssertEqual(old.map(\.name), ["Old"])
        XCTAssertEqual(old.first?.folders.map(\.path), ["/tmp/old"])
        XCTAssertEqual(old.first.map { [$0.includeJSON, $0.includeHTML, !$0.hidden.isEmpty, !$0.pinned.isEmpty] }, [false, false, false, false])
        XCTAssertEqual(Workspace.saved(in: [:]), [])
        XCTAssertEqual(Workspace.saved(in: ["workspaces": Data("not JSON".utf8)]), [])
    }

    /// B7.2: links to a line, as agents write them, are read, checked, and carried by `hashbrown://open`.
    func testLinksToALine() throws {
        XCTAssertTrue(LinkCheck.lineTarget("notes.md:120")! == ("notes.md", 120))
        XCTAssertTrue(LinkCheck.lineTarget("docs/notes.md:120:5")! == ("docs/notes.md", 120))
        XCTAssertTrue(LinkCheck.lineTarget("notes.md#L120")! == ("notes.md", 120))
        XCTAssertTrue(LinkCheck.lineTarget("notes.md#L120-L130")! == ("notes.md", 120))
        XCTAssertTrue(LinkCheck.lineTarget("#L7")! == ("", 7))
        for not in ["https://example.com:8080", "notes.md", "#l120", "#L", "#L0", "notes:120", "notes.md:abc", "#Lunch", "mailto:a@b.c", "notes.md#L1-x"] {
            XCTAssertNil(LinkCheck.lineTarget(not), not)
        }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("line-links-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("one\ntwo\nthree\n".utf8).write(to: folder.appendingPathComponent("notes.md"))
        var others: [String: Set<String>] = [:]
        func problem(_ target: String) -> String? { LinkCheck.problem(with: target, base: folder, own: [], others: &others) }
        XCTAssertNil(problem("notes.md:3"))
        XCTAssertNil(problem("notes.md#L1-L3"))
        XCTAssertEqual(problem("notes.md:4"), "No line 4 in notes.md, which has 3")
        XCTAssertEqual(problem("gone.md:1"), "No file at \(folder.appendingPathComponent("gone.md").standardizedFileURL.path)")
        XCTAssertNil(problem("#L40"), "this page's lines aren't counted here")

        let link = try XCTUnwrap(OpenLink.url(path: "/tmp/a b.md", line: 12))
        XCTAssertTrue(OpenLink.parse(link.absoluteString)! == ("/tmp/a b.md", nil, 12))
        XCTAssertTrue(OpenLink.parse("hashbrown://open?path=~/n.md&heading=Set%20up")! == ((("~/n.md") as NSString).expandingTildeInPath, "Set up", nil))
        XCTAssertNil(OpenLink.parse("hashbrown://activate?key=x"))
        XCTAssertNil(OpenLink.parse("hashbrown://open?line=3"))
    }

    /// B6.6: Find's Match Case and Whole Words.
    func testTextSearchOptions() {
        let text = "Cat cat catalog concat cat_food CAT."
        XCTAssertEqual(TextSearch.ranges(of: "cat", in: text).count, 6)
        XCTAssertEqual(TextSearch.ranges(of: "cat", in: text, options: .init(matchCase: true)).map(\.location), [4, 8, 19, 23])
        XCTAssertEqual(TextSearch.ranges(of: "cat", in: text, options: .init(wholeWords: true)).map(\.location), [0, 4, 32],
                       "a word ends at a space or punctuation; letters, digits and _ go on")
        XCTAssertEqual(TextSearch.ranges(of: "cat", in: text, options: .init(matchCase: true, wholeWords: true)).map(\.location), [4])
        XCTAssertEqual(TextSearch.ranges(of: "é", in: "Café, É", options: .init(wholeWords: true)).map(\.location), [6], "letters beyond ASCII are letters")
        XCTAssertEqual(TextSearch.ranges(of: "a b", in: "xa b a b", options: .init(wholeWords: true)).map(\.location), [5], "a phrase is whole at its two ends")
    }

    /// B6.3: search inside the sidebar's files, line by line.
    func testContentSearchFindsLines() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("content-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func write(_ name: String, _ data: Data) -> URL {
            let url = folder.appendingPathComponent(name)
            try? data.write(to: url)
            return url
        }
        let a = write("a.md", Data("# Report\n\nThe needle is here.\nNothing.\n   Needle again, indented.\n".utf8))
        let b = write("b.md", Data("Nothing to see.\n".utf8))
        let c = write("c.md", Data("first\r\nsecond NEEDLE\r\n".utf8))
        let latin = write("d.md", Data([0x6E, 0x65, 0x65, 0x64, 0x6C, 0x65, 0x20, 0xE9, 0x0A]))
        let long = write("e.md", Data((String(repeating: "word ", count: 100) + "needle" + String(repeating: " tail", count: 100) + "\n").utf8))
        let found = ContentSearch.search("needle", in: [a, b, c, latin, long, folder.appendingPathComponent("gone.md")])
        XCTAssertEqual(found.map(\.file), [a, c, latin, long], "files with a match, in the order given; a file that's gone is skipped")
        XCTAssertEqual(found.first?.hits, [.init(line: 3, text: "The needle is here."), .init(line: 5, text: "Needle again, indented.")],
                       "line numbers count from 1; the line is trimmed")
        XCTAssertEqual(found.dropFirst().first?.hits, [.init(line: 2, text: "second NEEDLE")], "Windows line endings")
        XCTAssertEqual(found.dropFirst(2).first?.hits.map(\.line), [1], "a file that isn't UTF-8 is still read")
        let snippet = found.last?.hits.first?.text ?? ""
        XCTAssertTrue(snippet.contains("needle") && snippet.count <= 120 && snippet.hasPrefix("…") && snippet.hasSuffix("…"),
                      "a long line is cut to the part around the match: \(snippet)")
        XCTAssertEqual(ContentSearch.search("needle", in: [a, c, long], limit: 2).flatMap(\.hits).count, 2, "at most `limit` lines in all")
        XCTAssertEqual(ContentSearch.search("  ", in: [a]), [], "nothing for an empty search")
    }

    func testCalloutBodyKeepsLinks() {
        guard case .callout(_, _, _, let body)? = MDDocument.parse("> [!NOTE] Title\n> See [the site](https://example.com) now.\n").blocks.first,
              case .paragraph(_, let inlines)? = body.first else { return XCTFail("callout with a body paragraph") }
        XCTAssertTrue(inlines.contains { if case .link(_, "https://example.com") = $0 { return true } else { return false } })
    }

    func testBackToBackCalloutsStaySeparate() {
        let blocks = MDDocument.parse("> [!NOTE]\n> One.\n\n> [!CAUTION] Hot\n> Two.\n").blocks
        XCTAssertEqual(blocks.count, 2)
        guard case .callout(_, .caution, "Hot", _)? = blocks.last else { return XCTFail("second callout") }
    }

    func testPrintAndExportUsePaper() throws {
        let page = try XCTUnwrap(PDFExporter.document(text: "# Hi\n\nBody.", filename: "a.md").page(at: 0))
        let image = page.thumbnail(of: NSSize(width: 60, height: 80), for: .mediaBox)
        let rep = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init))
        let corner = try XCTUnwrap(rep.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(corner.brightnessComponent, 0.9, "exported pages should be light paper, not dark ink")
    }

    func testMathGlyphsUseTheInkColor() throws {
        let image = MathRenderer.image(latex: "E = mc^2", fontSize: 32, color: .white, display: false)
        let rep = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init))
        var brightest: CGFloat = 0
        for x in 0..<rep.pixelsWide { for y in 0..<rep.pixelsHigh {
            guard let color = rep.colorAt(x: x, y: y), color.alphaComponent > 0.9 else { continue }
            brightest = max(brightest, color.redComponent)
        } }
        XCTAssertGreaterThan(brightest, 0.9, "glyphs drew black instead of the requested ink")
    }

    func testSpanEdgeSpacesStayOutsideMarkers() {
        let inlines: [MDInline] = [.strong([.text("bold ")]), .text("text "), .emphasis([.text(" it")])]
        XCTAssertEqual(MarkdownSerializer.serializeInlines(inlines), "**bold** text  *it*")
    }

    func testOrderedListNumbersStayInRange() {
        // Ten digits isn't a list marker, so this can't overflow when the second item is numbered.
        let huge = MDDocument.parse("9223372036854775807. one\n1. two\n")
        XCTAssertFalse(MarkdownSerializer.serializeDocument(huge).isEmpty)
        guard case .list(_, true, let start, _)? = MDDocument.parse("999999999. a\n1. b\n").blocks.first else {
            return XCTFail("nine digits should still start a list")
        }
        XCTAssertEqual(start, 999_999_999)
    }

    func testCodeFenceOutlastsBackticksInside() {
        let code = "```\n~~~~\n````\nafter"
        let saved = MarkdownSerializer.serialize([.code(id: UUID(), language: "md", text: code)])
        guard case .code(_, let language, let text)? = MDDocument.parse(saved).blocks.first else {
            return XCTFail("not a code block: \(saved)")
        }
        XCTAssertEqual(language, "md")
        XCTAssertEqual(text, code)
    }

    func testLongParagraphParsesInLinearTime() {
        let paragraph = String(repeating: "abcd ", count: 40_000) + String(repeating: "f00d", count: 25_000)
        let start = Date()
        _ = MDDocument.parse(paragraph)
        XCTAssertLessThan(Date().timeIntervalSince(start), 3, "300k characters should parse in well under a second")
    }

    /// A 200 KB JSON file in Quick Look (the owner's 191 KB agent log spun for good): colouring it found each span's
    /// place by copying the whole text again, 95 s of CPU for that file.
    func testABigJSONFilePreviewsQuickly() {
        let events = (0..<1100).map { "{\"id\":\($0),\"tool\":\"Read\",\"ok\":false,\"ms\":12.5,\"path\":\"Sources/File\($0).swift\",\"args\":{\"line\":\($0),\"pattern\":null,\"nested\":[1,2,{\"k\":\"v\"}]},\"output\":\"The quick brown fox 日本語 🎉\"}" }
        let json = "{\"events\":[" + events.joined(separator: ",") + "]}"
        XCTAssertGreaterThan(json.utf8.count, 150_000)
        let start = Date()
        let pdf = PDFExporter.document(prepared: FilePrep.prepare(data: Data(json.utf8), filename: "log.json"), baseURL: nil, quickLook: true)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5, "Quick Look gives up long before this")
        XCTAssertTrue(pdf.string?.contains("File1099.swift") == true, "every line is drawn")

        // Each span still lands on its own characters after ones that take two UTF-16 units (🎉) or are one of
        // several scalars (é written as e and its accent).
        let text = "{\"🎉e\u{301}\": \"x\", \"k\": 1}"
        let attr = NSMutableAttributedString(string: text)
        PDFExporter.colour(attr, text: text, language: "json", theme: .paper)
        let ns = text as NSString
        func colour(of word: String) -> NSColor? { attr.attribute(.foregroundColor, at: ns.range(of: word).location, effectiveRange: nil) as? NSColor }
        XCTAssertEqual(colour(of: "\"k\""), HBTheme.paper.color(for: .key))
        XCTAssertEqual(colour(of: "1"), HBTheme.paper.color(for: .number))
        XCTAssertEqual(colour(of: "\"x\""), HBTheme.paper.color(for: .string))
        XCTAssertNil(colour(of: ": 1"), "the colon after a key is plain")
    }

    func testPDFTableCellsKeepEveryLine() {
        let long = (1...40).map { "word\($0)" }.joined(separator: " ")
        let text = PDFExporter.document(text: "| a | b |\n|---|---|\n| x | \(long) |\n", filename: "t.md").string ?? ""
        XCTAssertTrue(text.contains("word1 ") && text.contains("word40"), "a wrapped cell lost lines: \(text)")

        // A cell taller than a page carries on over the next pages.
        let huge = (1...3000).map { "w\($0)" }.joined(separator: " ")
        let pdf = PDFExporter.document(text: "| a | b |\n|---|---|\n| x | \(huge) |\n", filename: "t.md")
        XCTAssertGreaterThan(pdf.pageCount, 1)
        XCTAssertTrue(pdf.string?.contains("w3000") == true, "the end of a page-long cell went missing")
    }

    /// Parse, save as the serializer would after an edit, and parse again.
    private func cycled(_ markdown: String) -> [MDBlock] {
        MDDocument.parse(MarkdownSerializer.serialize(MDDocument.parse(markdown).blocks)).blocks
    }

    func testTablePipesSurviveASave() {
        guard case .table(_, _, _, let rows)? = cycled("| A | B |\n|---|---|\n| \\| | x |\n").first else { return XCTFail("not a table") }
        XCTAssertEqual(rows.first?.map(\.plain), ["|", "x"])
    }

    func testTableBreaksSurviveASave() {
        let original = "| A | B |\n|---|---|\n| old<br />line | neighbor |\n"
        var document = MDDocument.parse(original)
        guard case .table(let id, let align, let header, var rows)? = document.blocks.first else { return XCTFail("not a table") }
        rows[0][1] = MDCell(inlines: InlineParser.parse("first\nsecond | third"))
        document.blocks[0] = .table(id: id, align: align, header: header, rows: rows)
        let saved = MarkdownSerializer.serializeDocument(document)
        XCTAssertTrue(saved.contains("old<br />line"), saved)
        XCTAssertTrue(saved.contains("first<br>second \\| third"), saved)
        XCTAssertEqual(saved.components(separatedBy: "\n").count, original.components(separatedBy: "\n").count)
        guard case .table(_, _, _, let reopened)? = MDDocument.parse(saved).blocks.first else { return XCTFail("table did not reopen") }
        XCTAssertEqual(reopened[0].map(\.plain), ["old\nline", "first\nsecond | third"])
    }

    func testTableBreakDoesNotChangeCodeSpanContents() {
        let code = InlineParser.parse("`a\nb`")
        XCTAssertEqual(code, [.code("a\nb")])
        let table: [MDBlock] = [.table(id: UUID(), align: [.left], header: [MDCell(inlines: InlineParser.parse("A"))],
                                     rows: [[MDCell(inlines: code)]])]
        let saved = MarkdownSerializer.serialize(table)
        XCTAssertEqual(saved, "| A |\n| --- |\n| `a`<br>`b` |")
        guard case .table(_, _, _, let rows)? = MDDocument.parse(saved).blocks.first else { return XCTFail("table did not reopen") }
        XCTAssertEqual(rows[0][0].plain, "a\nb")
    }

    func testFactSheetTableKeepsEveryUntouchedCellSource() {
        let original = [
            "| Year | Amount | Note |",
            "| :--- | ---: | --- |",
            #"| 2025: 36,781 loans, \$184.02 billion | 36,781 / \$184,019,587k | Includes the State Bank of India duplicate (4 loans, $10.7 million). Without it: 36,777 / $184.01 billion. |"#,
            #"| "Dollar volume did fall from 2021 through 2023" | $151.48B, $150.73B, \$125.40B | True on both original and revised files. |"#
        ].joined(separator: "\n") + "\n"
        var document = MDDocument.parse(original)
        guard case .table(let id, let align, let header, var rows)? = document.blocks.first else { return XCTFail("Fact Sheet table did not parse") }
        rows[0][0].inlines = InlineParser.parse(#"2025: 36,781 loans, \$184.02 billion TEST"# + "\nsecond line")
        document.blocks[0] = .table(id: id, align: align, header: header, rows: rows)
        let edited = MarkdownSerializer.serializeDocument(document)
        let expected = original.replacingOccurrences(of: #"\$184.02 billion |"#, with: #"\$184.02 billion TEST<br>second line |"#)
        XCTAssertEqual(edited, expected, "editing one cell must leave every other Fact Sheet cell byte-for-byte alone")

        var inserted = MDDocument.parse(original)
        guard case .table(let rowID, let rowAlign, let rowHeader, var rowCells)? = inserted.blocks.first else { return XCTFail("table did not reopen") }
        rowCells.insert(Array(repeating: MDCell(inlines: []), count: rowHeader.count), at: 1)
        inserted.blocks[0] = .table(id: rowID, align: rowAlign, header: rowHeader, rows: rowCells)
        let secondRow = #"| "Dollar volume did fall from 2021 through 2023" | $151.48B, $150.73B, \$125.40B | True on both original and revised files. |"#
        XCTAssertEqual(MarkdownSerializer.serializeDocument(inserted), original.replacingOccurrences(of: secondRow, with: "|  |  |  |\n" + secondRow),
                       "inserting a row must copy the original header, separator and other rows exactly")
        var renamed = MDDocument.parse(original)
        guard case .table(let headerID, let headerAlign, var headerCells, let bodyRows)? = renamed.blocks.first else { return XCTFail("table did not reopen") }
        headerCells[0] = MDCell(inlines: InlineParser.parse("Period"))
        renamed.blocks[0] = .table(id: headerID, align: headerAlign, header: headerCells, rows: bodyRows)
        XCTAssertEqual(MarkdownSerializer.serializeDocument(renamed), original.replacingOccurrences(of: "| Year |", with: "| Period |"),
                       "replacing the first header cell still keeps the rule and body source")

        let reviewed = original.replacingOccurrences(of: "| Year |", with: "| Article says |")
            .replacingOccurrences(of: "True on both original and revised files.", with: "__bold__ True on both original and revised files.")
        var reviewedDocument = MDDocument.parse(reviewed)
        guard case .table(let reviewedID, let reviewedAlign, var reviewedHeader, let reviewedRows)? = reviewedDocument.blocks.first else {
            return XCTFail("reviewed Fact Sheet did not parse")
        }
        reviewedHeader[0].inlines = InlineParser.parse("Article says X")
        reviewedDocument.blocks[0] = .table(id: reviewedID, align: reviewedAlign, header: reviewedHeader, rows: reviewedRows)
        XCTAssertEqual(MarkdownSerializer.serializeDocument(reviewedDocument), reviewed.replacingOccurrences(of: "| Article says |", with: "| Article says X |"),
                       "editing only the Fact Sheet header keeps bare dollars, escaped dollars and __bold__ byte for byte")

        let uneven = "A|B  \n:---|---: \nold |  \\$7 and \\| pipe  \n"
        var narrow = MDDocument.parse(uneven)
        guard case .table(let narrowID, let narrowAlign, let narrowHeader, var narrowRows)? = narrow.blocks.first else { return XCTFail("uneven table did not parse") }
        narrowRows[0][0].inlines = InlineParser.parse("edited")
        narrow.blocks[0] = .table(id: narrowID, align: narrowAlign, header: narrowHeader, rows: narrowRows)
        XCTAssertEqual(MarkdownSerializer.serializeDocument(narrow), "A|B  \n:---|---: \n edited |  \\$7 and \\| pipe  \n",
                       "a cell edit keeps an uneven row's other cell, escapes, separators and trailing spaces")
        var wider = MDDocument.parse(uneven)
        guard case .table(let widerID, var widerAlign, var widerHeader, var widerRows)? = wider.blocks.first else { return XCTFail("table did not reopen") }
        widerAlign.insert(.left, at: 1)
        widerHeader.insert(MDCell(inlines: []), at: 1)
        widerRows[0].insert(MDCell(inlines: []), at: 1)
        wider.blocks[0] = .table(id: widerID, align: widerAlign, header: widerHeader, rows: widerRows)
        XCTAssertTrue(MarkdownSerializer.serializeDocument(wider).contains("old |  |  \\$7 and \\| pipe  \n"),
                      "adding a column keeps each existing cell's exact source")
    }

    func testCurrencyDoesNotBecomeInlineMath() {
        for sentence in ["$1.19 billion too low and 2025 about $0.24 billion", "$5 and $x", "$12.50 and $3.00",
                         #"$1.19 and \$x"#, #"$5 and \$total in the sheet"#, #"Costs $5. See \$x for the variable."#] {
            let inlines = InlineParser.parse(sentence)
            XCTAssertEqual(inlines.plain, sentence.replacingOccurrences(of: #"\$"#, with: "$"))
            XCTAssertFalse(inlines.contains { if case .math = $0 { return true }; return false }, sentence)
        }
        for expression in ["$x^2$", "$100/2$", "$2 + 2$", "$100$", #"$2 \times 2$"#] {
            XCTAssertTrue(InlineParser.parse(expression).contains { if case .math = $0 { return true }; return false }, expression)
        }
        let sentence = "$1.19 billion too low and 2025 about $0.24 billion"
        guard case .paragraph(_, let reopened)? = cycled(sentence).first else { return XCTFail("currency did not reopen as prose") }
        XCTAssertEqual(reopened.plain, sentence)
        XCTAssertFalse(reopened.contains { if case .math = $0 { return true }; return false })
        XCTAssertTrue(PDFExporter.document(text: sentence, filename: "currency.md").string?.contains(sentence) == true)
    }

    func testSourceRangesFollowExactFileText() {
        let text = "\u{feff}Alpha\r\n\r\nAlpha\r\n"
        let document = MDDocument.parse(text)
        let ranges = MarkdownSerializer.sourceRanges(document)
        XCTAssertEqual(MarkdownSerializer.serializeDocument(document), text)
        XCTAssertEqual(document.blocks.count, 2)
        XCTAssertEqual(ranges[document.blocks[0].id], NSRange(location: 1, length: 5))
        XCTAssertEqual(ranges[document.blocks[1].id], NSRange(location: 10, length: 5))
    }

    /// Which changes under a listed folder are a reason to scan it again: the ones that can alter the
    /// list or its marks, and not a build's output, Git's own bookkeeping or an editor's scratch files.
    func testOnlyChangesTheSidebarShowsAreAReasonToScan() {
        let root = "/work/dev"
        func matters(_ path: String, folder: Bool = false, restructured: Bool = false, json: Bool = false) -> Bool {
            FolderScan.matters(root + "/" + path, under: root, isFolder: folder, restructured: restructured, json: json)
        }
        // Files the sidebar lists, whatever happened to them.
        XCTAssertTrue(matters("notes/plan.md"))
        XCTAssertTrue(matters("README.MD", restructured: true))
        XCTAssertTrue(matters("site/.github/pull_request_template.md"), "an agent's folder is listed")
        XCTAssertTrue(matters("data/list.json", json: true))
        XCTAssertFalse(matters("data/list.json"), "JSON is listed only when the workspace asks")
        XCTAssertTrue(FolderScan.matters(root + "/reports/page.html", under: root, isFolder: false, restructured: true, json: false, html: true))
        XCTAssertTrue(FolderScan.matters(root + "/reports/page.HTM", under: root, isFolder: false, restructured: true, json: false, html: true))
        XCTAssertFalse(matters("reports/page.html"), "HTML is listed only when the workspace asks")
        // What a build, an editor and the system write.
        for path in ["app/.build/debug/Core.o", "app/build/out.bin", "app/main.swift", "notes/.plan.md.swp", "notes/.DS_Store",
                     "site/node_modules/pkg/README.md", "app/.build/checkouts/dep/README.md", "notes/plan.md~", "Makefile"] {
            XCTAssertFalse(matters(path, restructured: true), path)
        }
        // Folders: made, removed or moved, not merely written in; and not the ones the walk never enters.
        XCTAssertTrue(matters("notes/2026", folder: true, restructured: true))
        XCTAssertFalse(matters("notes/2026", folder: true))
        XCTAssertFalse(matters("app/.build", folder: true, restructured: true))
        XCTAssertFalse(matters("site/node_modules", folder: true, restructured: true))
        XCTAssertFalse(matters("app/.build/debug/Core.build", folder: true, restructured: true))
        // A repository: only what its marks are read from.
        XCTAssertTrue(matters("app/.git/index", restructured: true), "staging and commits")
        XCTAssertTrue(matters("app/.git/HEAD"), "a checkout")
        XCTAssertTrue(matters("app/.git/refs/heads/main", restructured: true), "a commit moves its branch")
        XCTAssertTrue(matters("app/.git", folder: true, restructured: true), "a repository made or removed")
        for path in ["app/.git/index.lock", "app/.git/objects/ab/cdef", "app/.git/logs/HEAD", "app/.git/FETCH_HEAD", "app/.git/COMMIT_EDITMSG"] {
            XCTAssertFalse(matters(path, restructured: true), path)
        }
        XCTAssertFalse(matters("app/.git/objects/ab", folder: true, restructured: true))
        // Something outside the folder is never passed over: the watch itself is the judge of what it reports.
        XCTAssertTrue(FolderScan.matters("/elsewhere/x.o", under: root, isFolder: false, restructured: false, json: false))
    }

    /// A new row is empty until it's typed in, and a file saved with one must open as the same table.
    /// GitHub's own answers (`gh api markdown`, 2026-11-12): `||`, `| |` and `|  |  |` are rows; `|` ends the table.
    func testAnEmptyTableRowIsARow() {
        for empty in ["||", "| |", "|  |  |"] {
            guard case .table(_, _, _, let rows)? = MDDocument.parse("| A | B |\n|---|---|\n| one | x |\n\(empty)\n| two | y |\n").blocks.first else { return XCTFail("not a table") }
            XCTAssertEqual(rows.map { $0.map(\.plain) }, [["one", "x"], ["", ""], ["two", "y"]], empty)
        }
        let blocks = MDDocument.parse("| A | B |\n|---|---|\n| one | x |\n|\n| two | y |\n").blocks
        guard case .table(_, _, _, let rows)? = blocks.first else { return XCTFail("not a table") }
        XCTAssertEqual(rows.map { $0.map(\.plain) }, [["one", "x"]])
        XCTAssertEqual(blocks.count, 2, "what follows a pipe alone is a paragraph")
    }

    func testInlineCodeKeepsItsBackticks() {
        for code in ["a``b", "`tick", "tick`", " padded ", "```"] {
            guard case .paragraph(_, let inlines)? = cycled(MarkdownSerializer.serializeInlines([.text("x "), .code(code), .text(" y")])).first else {
                return XCTFail("not a paragraph for \(code)")
            }
            XCTAssertEqual(inlines, [.text("x "), .code(code), .text(" y")], "code \(code.debugDescription)")
        }
        guard case .paragraph(_, let inlines)? = MDDocument.parse("Before ```a``b``` after, and ``` stray.").blocks.first else { return XCTFail() }
        XCTAssertEqual(inlines.first { if case .code = $0 { return true }; return false }, .code("a``b"))
    }

    func testListNumbersNeverPassNineDigits() {
        guard case .list(_, true, let start, let items)? = cycled("999999999. alpha\n1. beta\n").first else { return XCTFail("not a list") }
        XCTAssertEqual(start, 999_999_999)
        XCTAssertEqual(items.count, 2)
    }

    func testTallFirstRowStartsUnderItsHeading() throws {
        let intro = (1...24).map { "Paragraph \($0)." }.joined(separator: "\n\n")
        let cell = String(repeating: "longrow ", count: 1200)
        let pdf = PDFExporter.document(text: intro + "\n\n## Table title\n\n| Only |\n|---|\n| \(cell) |\n", filename: "t.md")
        for index in 0..<pdf.pageCount {
            let text = pdf.page(at: index)?.string ?? ""
            guard text.contains("Table title") else { continue }
            XCTAssertTrue(text.contains("Only") && text.contains("longrow"), "the heading's page should hold the header and the row's start")
            return
        }
        XCTFail("heading not found")
    }

    /// Every pair of everyday fragments, in each kind of block, means the same after a save.
    func testSavingKeepsTheMeaningOfEverydayText() {
        let pieces = ["It costs $5 and $10.", "Run `make build` first.", "See **bold** and *italic* text.", "Path C:\\Users\\me here.",
            "my_var_name and __init__ too", "2*3 = 6 and 4 * 5", "a [link](https://x.com/a_b) here", "email me@x.com now",
            "~~gone~~ but ~ tilde", "use `a*b` or `x_y`", "5 > 3 and 2 < 4", "C# and F#", "a\\*literal star\\*", "an ![img](p.png) inline",
            "under_score_", "*emph with `code*` inside*", "**bold [link](u) end**", "ratio 1:2 | pipe", "math $x^2$ inline",
            "a_b*c_d", "[bracket] text", "`` double `tick` code ``", "***both***", "_under emph_", "x*y*z", "price $3.50/lb"]
        var changed: [String] = []
        for prefix in ["", "- ", "1. ", "> ", "## "] {
            for a in pieces { for b in pieces {
                let text = prefix + a + " " + b
                let first = MDDocument.parse(text).blocks
                let again = MDDocument.parse(MarkdownSerializer.serialize(first)).blocks
                if MarkdownDump.structure(first) != MarkdownDump.structure(again) { changed.append(text) }
            } }
        }
        XCTAssertEqual(changed, [], "saving changed what these mean")
    }

    func testSetextHeadings() {
        XCTAssertEqual(MarkdownDump.structure(MDDocument.parse("Title\n=====\n\nSub\n---\n\nBody").blocks), "h1: Title\nh2: Sub\np: Body")
    }

    func testFrontMatterStaysFrontMatter() {
        let doc = MDDocument.parse("---\ntitle: Notes\ntags: [a, b]\n---\n\n# Real\n")
        guard case .code(let id, MDBlock.frontMatter?, let text)? = doc.blocks.first else { return XCTFail("no front matter") }
        XCTAssertEqual(text, "title: Notes\ntags: [a, b]")
        // Edited, it's written back between rules, not fenced.
        var edited = doc
        edited.blocks[0] = .code(id: id, language: MDBlock.frontMatter, text: "title: Changed")
        XCTAssertEqual(MarkdownSerializer.serializeDocument(edited), "---\ntitle: Changed\n---\n\n# Real\n")
        // A document that only starts with a rule isn't front matter. (The line over the second rule is a
        // setext heading, as in CommonMark.)
        XCTAssertEqual(MarkdownDump.structure(MDDocument.parse("---\nJust a line.\n---\n").blocks), "rule\nh2: Just a line.")
    }

    func testTableCellsKeepTheirEscapes() {
        guard case .table(_, _, _, let rows)? = cycled("| a |\n|---|\n| \\*x\\* and \\| |\n").first else { return XCTFail("not a table") }
        XCTAssertEqual(rows.first?.first?.inlines, [.text("*x* and |")])
    }

    func testHeadingsOverTwoLinesStayHeadings() {
        for text in ["First\nsecond\n===\n", "First\nsecond\n---\n"] {
            let first = MDDocument.parse(text).blocks
            XCTAssertEqual(MarkdownDump.structure(cycled(text)), MarkdownDump.structure(first), text)
        }
    }

    func testAFencedBlockNamedFrontMatterStaysFenced() {
        let text = "Intro.\n\n```frontmatter\ntitle: x\n```\n"
        XCTAssertEqual(MarkdownDump.structure(cycled(text)), MarkdownDump.structure(MDDocument.parse(text).blocks))
    }

    func testARowEndingInABackslashKeepsIt() {
        guard case .table(_, _, _, let rows)? = cycled("| a | b |\n|---|---|\n| one | C:\\\n").first else { return XCTFail("not a table") }
        XCTAssertEqual(rows.first?.last?.plain, "C:\\")
    }

    func testFolderScanListsOnlyMarkdownAndSkipsWhatItShould() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("hb-scan-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        for path in ["Note 10.md", "Note 2.md", "b.qmd", "notes.txt", "README",
                     "docs/guide.markdown", "docs/deep/er/x.md", "empty/only.txt",
                     ".git/HEAD.md", "node_modules/pkg/README.md", "Built.app/Contents/Resources/welcome.md",
                     ".claude/skills/review.md", ".github/pull_request_template.md", ".cache/notes.md"] {
            let file = root.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
        }
        // A link back up the tree would loop for ever if it were followed.
        try fm.createSymbolicLink(at: root.appendingPathComponent("docs/loop"), withDestinationURL: root)

        func names(_ node: FolderNode) -> [String] {
            (node.children ?? []).flatMap { child in
                child.children == nil ? [child.name] : ["\(child.name)/"] + names(child).map { "\(child.name)/\($0)" }
            }
        }
        let tree = FolderScan.scan(root)
        // Hidden folders stay out, except the ones coding agents and GitHub keep Markdown in.
        XCTAssertEqual(names(tree), [".claude/", ".claude/skills/", ".claude/skills/review.md", ".github/", ".github/pull_request_template.md",
                                     "docs/", "docs/deep/", "docs/deep/er/", "docs/deep/er/x.md", "docs/guide.markdown",
                                     "b.qmd", "Note 2.md", "Note 10.md"])
        XCTAssertEqual(tree.files.map(\.lastPathComponent), ["review.md", "pull_request_template.md", "x.md", "guide.markdown", "b.qmd", "Note 2.md", "Note 10.md"])
        XCTAssertEqual(FolderScan.scan(root.appendingPathComponent("missing")).children, [])
    }

    /// A folder made with New Folder… is listed while there's no file of any kind under it, waiting for its
    /// first page. Other empty folders stay out, as a build's would otherwise fill the sidebar.
    func testAFolderMadeHereIsListedWhileItIsEmpty() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("hb-empty-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        for path in ["README.md", "notes/a.md", "code/main.c", "drafts/.DS_Store"] {
            let file = root.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: file)
        }
        for path in ["notes/later", "plans/2027/spring", "code/out", "code/build/cache", "pictures/raw"] {
            try fm.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try Data("x".utf8).write(to: root.appendingPathComponent("pictures/one.png"))

        func names(_ node: FolderNode) -> [String] {
            (node.children ?? []).flatMap { child in
                child.children == nil ? [child.name] : ["\(child.name)/"] + names(child).map { "\(child.name)/\($0)" }
            }
        }
        XCTAssertEqual(names(FolderScan.scan(root)), ["notes/", "notes/a.md", "README.md"])
        // Made here: `drafts` (a `.DS_Store` doesn't count as a file), a folder in a folder of pages, the last
        // of three one inside the other, and one under a folder that otherwise has nothing to list. Not
        // `pictures/raw`, never asked for, nor `pictures`, which was but holds a file of another kind.
        let made = Set(["drafts", "notes/later", "plans/2027/spring", "code/out", "pictures"].map { root.appendingPathComponent($0, isDirectory: true) })
        let tree = FolderScan.scan(root, keep: made)
        XCTAssertEqual(names(tree), ["code/", "code/out/", "drafts/", "notes/", "notes/later/", "notes/a.md", "plans/", "plans/2027/", "plans/2027/spring/", "README.md"])
        XCTAssertEqual(tree.files.map(\.lastPathComponent), ["a.md", "README.md"])
        // Search is for files: an empty folder never matches.
        XCTAssertNil(FolderScan.filter(tree, query: "later"))
        // A folder added to the sidebar with nothing in it but the folders made there shows them.
        XCTAssertEqual(names(FolderScan.scan(root.appendingPathComponent("plans"), keep: made)), ["2027/", "2027/spring/"])
    }

    /// The sidebar lists Markdown whether Git ignores it or not (notes kept out of a public repository are
    /// what it's for), and never reads a folder the workspace hides.
    func testFolderScanListsWhatGitIgnoresAndLeavesHiddenFoldersUnread() throws {
        try XCTSkipUnless(GitTool.available, "needs git")
        let fm = FileManager.default
        // By its real path: the temporary folder is reached through a link (/var), and a walk names what it
        // finds by where it really is.
        let made = fm.temporaryDirectory.appendingPathComponent("hb-git-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: made, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: made) }
        guard let real = realpath(made.path, nil) else { return XCTFail("no real path") }
        defer { free(real) }
        let root = URL(fileURLWithPath: String(cString: real), isDirectory: true)
        func write(_ paths: [String]) throws {
            for path in paths {
                let file = root.appendingPathComponent(path)
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("x".utf8).write(to: file)
            }
        }
        func files(_ node: FolderNode, under base: URL) -> [String] {
            let prefix = base.resolvingSymlinksInPath().path.count + 1
            return node.files.map { String($0.resolvingSymlinksInPath().path.dropFirst(prefix)) }.sorted()
        }
        try write(["loose/notes.md", "loose/node_modules/pkg/readme.md", "loose/.cache/hidden.md", "loose/.claude/skill.md", "loose/data.json", "loose/report.html",
                   "repo/tracked.md", "repo/untracked.md", "repo/ignored.md", "repo/build/out.md", "repo/build/big.json", "repo/docs/guide.md", "repo/docs/summary.htm",
                   "repo/.github/pull.md", "repo/.vscode/hidden.md", "repo/data.json", "repo/deleted.md", "repo/node_modules/pkg/readme.md",
                   "repo/Built.app/Contents/readme.md", "repo/nested/inner.md", "repo/nested/skip.md", "repo/notes.txt"])
        try Data("ignored.md\nbuild/\n".utf8).write(to: root.appendingPathComponent("repo/.gitignore"))
        try Data("skip.md\n".utf8).write(to: root.appendingPathComponent("repo/nested/.gitignore"))
        let repo = root.appendingPathComponent("repo", isDirectory: true)

        // Before it's a repository: everything that isn't hidden, in node_modules or in a package.
        let everything = ["loose/.claude/skill.md", "loose/notes.md", "repo/.github/pull.md", "repo/build/out.md", "repo/deleted.md", "repo/docs/guide.md",
                          "repo/ignored.md", "repo/nested/inner.md", "repo/nested/skip.md", "repo/tracked.md", "repo/untracked.md"]
        XCTAssertEqual(files(FolderScan.scan(root), under: root), everything)

        XCTAssertEqual(plainGit(repo, ["init", "-q"]).status, 0)
        XCTAssertEqual(plainGit(repo.appendingPathComponent("nested", isDirectory: true), ["init", "-q"]).status, 0)
        XCTAssertEqual(plainGit(repo, ["add", "tracked.md", "docs/guide.md", "data.json", "deleted.md"]).status, 0)
        try fm.removeItem(at: repo.appendingPathComponent("deleted.md"))

        // As a repository, the same: what `.gitignore` leaves out (ignored.md, build/, nested/skip.md) is listed
        // with the rest. Only the file that's gone from the disk has gone from the list.
        let listing = FolderScan.listing(root)
        XCTAssertEqual(files(listing.tree, under: root), everything.filter { $0 != "repo/deleted.md" })
        // The repositories it came across, for their marks.
        XCTAssertEqual(Set(listing.repositories.map(\.lastPathComponent)), ["repo", "nested"])
        // JSON files come too when they're asked for, by the same rules.
        XCTAssertEqual(files(FolderScan.scan(root, json: true), under: root), ["loose/.claude/skill.md", "loose/data.json", "loose/notes.md", "repo/.github/pull.md",
                                                                               "repo/build/big.json", "repo/build/out.md", "repo/data.json", "repo/docs/guide.md", "repo/ignored.md",
                                                                               "repo/nested/inner.md", "repo/nested/skip.md", "repo/tracked.md", "repo/untracked.md"])
        XCTAssertEqual(files(FolderScan.scan(root, html: true), under: root),
                       (everything.filter { $0 != "repo/deleted.md" } + ["loose/report.html", "repo/docs/summary.htm"]).sorted())
        XCTAssertNotNil(FolderScan.filter(FolderScan.scan(root, html: true), query: "summary")?.files.first)
        XCTAssertEqual(files(FolderScan.scan(root, json: true, html: true), under: root).count,
                       files(FolderScan.scan(root, json: true), under: root).count + 2)
        // A folder inside a repository has no `.git` of its own, and still knows its repository.
        let docs = FolderScan.listing(repo.appendingPathComponent("docs", isDirectory: true))
        XCTAssertEqual(files(docs.tree, under: repo), ["docs/guide.md"])
        XCTAssertEqual(docs.repositories.map { $0.resolvingSymlinksInPath().path }, [repo.resolvingSymlinksInPath().path])

        // A hidden folder isn't listed, and nothing under it either.
        let build = repo.appendingPathComponent("build", isDirectory: true), nested = repo.appendingPathComponent("nested", isDirectory: true)
        let hiding = FolderScan.listing(root, hidden: [build, nested])
        XCTAssertEqual(files(hiding.tree, under: root), ["loose/.claude/skill.md", "loose/notes.md", "repo/.github/pull.md", "repo/docs/guide.md",
                                                         "repo/ignored.md", "repo/tracked.md", "repo/untracked.md"])
        // Nor is it read: the repository inside one was never come across.
        XCTAssertEqual(Set(hiding.repositories.map(\.lastPathComponent)), ["repo"])
        // Hiding the folder that was added leaves it empty, and a folder that isn't there hides nothing.
        XCTAssertEqual(FolderScan.scan(repo, hidden: [repo]).children, [])
        XCTAssertEqual(files(FolderScan.scan(root, hidden: [root.appendingPathComponent("nowhere", isDirectory: true)]), under: root), everything.filter { $0 != "repo/deleted.md" })

        // What the Finder hides by a flag, as it does ~/Library, stays out like a name with a dot.
        try write(["flagged/in.md", "loose/flagged.md"])
        XCTAssertEqual(chflags(root.appendingPathComponent("flagged").path, UInt32(UF_HIDDEN)), 0)
        XCTAssertEqual(chflags(root.appendingPathComponent("loose/flagged.md").path, UInt32(UF_HIDDEN)), 0)
        XCTAssertEqual(files(FolderScan.scan(root), under: root), everything.filter { $0 != "repo/deleted.md" })

        // Folders first, then files, in Finder's order, each by the address the system gives it: a sidebar's
        // open folders, and a workspace's hidden ones, are remembered by these addresses.
        let plain = root.appendingPathComponent("plain", isDirectory: true)
        try write(["plain/Note 10.md", "plain/Note 2.md", "plain/a/b/deep.md", "plain/a/top.md", "plain/.claude/skill.md"])
        let tree = FolderScan.scan(plain)
        XCTAssertEqual(tree.children?.map(\.name), [".claude", "a", "Note 2.md", "Note 10.md"])
        let system = try fm.contentsOfDirectory(at: plain, includingPropertiesForKeys: nil).map(\.absoluteString).sorted()
        XCTAssertEqual(tree.children?.map(\.url.absoluteString).sorted(), system)
        // The same through a link in the path, as the temporary folder is.
        let linked = made.appendingPathComponent("plain", isDirectory: true)
        XCTAssertEqual(FolderScan.scan(linked).children?.map(\.url.absoluteString).sorted(),
                       try fm.contentsOfDirectory(at: linked, includingPropertiesForKeys: nil).map(\.absoluteString).sorted())
    }

    /// A repository's own config can name programs: an fsmonitor, filters (here one through an included file),
    /// and gpg for a signed commit. The commands the sidebar and history run must start none of them, which
    /// plain git, run first on the same repository, does. A git that hangs is stopped with what it started.
    func testGitRunsNoProgramTheRepositoryNames() throws {
        try XCTSkipUnless(GitTool.available, "needs git")
        let fm = FileManager.default
        let made = fm.temporaryDirectory.appendingPathComponent("hb-canary-\(UUID().uuidString)", isDirectory: true)
        let repo = made.appendingPathComponent("repo", isDirectory: true)
        let tools = made.appendingPathComponent("tools", isDirectory: true)
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        try fm.createDirectory(at: tools, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: made) }
        let marker = tools.appendingPathComponent("ran")
        // One script per program: git runs `gpg.program` as a path, without a shell to pass it arguments.
        func canary(_ role: String) throws -> String {
            let script = tools.appendingPathComponent("canary-\(role)")
            try Data("#!/bin/sh\necho \(role) >> '\(marker.path)'\ncat\n".utf8).write(to: script)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
            return script.path
        }
        func ran() -> Set<String> { Set(((try? String(contentsOf: marker, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)) }
        func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: repo.appendingPathComponent(name)) }
        func git(_ arguments: [String]) -> String? { GitTool.run(arguments, in: repo).map { String(decoding: $0, as: UTF8.self) } }
        // As git names it: the temporary folder is reached through a link (/var).
        let realRepo = try XCTUnwrap(realpath(repo.path, nil).map { pointer in defer { free(pointer) }; return String(cString: pointer) })
        func setup(_ arguments: [String]) -> String {
            let result = plainGit(repo, arguments)
            XCTAssertEqual(result.status, 0, "\(arguments)")
            return result.output
        }

        try write(".gitattributes", "a.md filter=evil\nb.md filter=proc\nc.md filter=inc\n")
        try write("a.md", "one\n"); try write("b.md", "uno\n"); try write("c.md", "ein\n")
        _ = setup(["init", "-q"])
        _ = setup(["add", "-A"])
        _ = setup(["commit", "-qm", "base"])
        try write("a.md", "two\n")
        _ = setup(["add", "a.md"])
        _ = setup(["commit", "-qm", "second"])
        // The newest commit again, carrying a signature, so showing its history would want to check it.
        let object = setup(["cat-file", "commit", "HEAD"])
        let signature = "gpgsig -----BEGIN PGP SIGNATURE-----\n \n iQEzBAABCAAdFiEE\n -----END PGP SIGNATURE-----\n"
        let signed = object.replacingOccurrences(of: "\n\nsecond", with: "\n" + signature + "\nsecond")
        try Data(signed.utf8).write(to: tools.appendingPathComponent("signed"))
        let hash = setup(["hash-object", "-t", "commit", "-w", tools.appendingPathComponent("signed").path]).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = setup(["update-ref", "HEAD", hash])

        let config = repo.appendingPathComponent(".git/config")
        let included = repo.appendingPathComponent(".git/extra.config")
        try Data("[filter \"inc\"]\n\tclean = \(try canary("include"))\n".utf8).write(to: included)
        let armed = """
            [core]\n\tfsmonitor = \(try canary("fsmonitor"))\n[filter "evil"]\n\tclean = \(try canary("clean"))
            [filter "proc"]\n\tprocess = \(try canary("process"))\n[log]\n\tshowSignature = true\n[gpg]\n\tprogram = \(try canary("gpg"))
            [include]\n\tpath = extra.config\n
            """
        try Data((try String(contentsOf: config, encoding: .utf8) + armed).utf8).write(to: config)
        // Changed files of the same length with an old date: status has to read them, through the filters.
        func dirty() throws {
            for (name, text) in [("a.md", "owt\n"), ("b.md", "onu\n"), ("c.md", "nie\n")] {
                try write(name, text)
                try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: repo.appendingPathComponent(name).path)
            }
        }
        let status = ["status", "--porcelain=v1", "-z", "--untracked-files=all", "--", "*.md"]
        let history = ["log", "--follow", "--format=%H%x1f%aI%x1f%an%x1f%s", "--name-only", "--", "a.md"]

        // Plain git, as before: every program the config names runs.
        try dirty()
        plainGit(repo, status)
        plainGit(repo, history)
        XCTAssertEqual(ran(), ["fsmonitor", "clean", "process", "include", "gpg"], "the repository is armed: plain git runs every program it names")

        try? fm.removeItem(at: marker)
        try dirty()
        XCTAssertEqual(git(["rev-parse", "--show-toplevel"])?.trimmingCharacters(in: .newlines), realRepo)
        let changed = try XCTUnwrap(git(status), "status still answers with its filters off")
        XCTAssertEqual(Set(changed.split(separator: "\0").map(String.init)), [" M a.md", " M b.md", " M c.md"])
        let listed = try XCTUnwrap(git(history))
        XCTAssertTrue(listed.contains(hash) && listed.contains("second"), listed)
        XCTAssertEqual(git(["show", "HEAD:./a.md"]), "two\n")
        XCTAssertEqual(git(["show", "\(hash):a.md"]), "two\n")
        XCTAssertNotNil(git(["show", "--no-patch", hash]))
        XCTAssertEqual(ran(), [], "no program the repository names ran")

        // A shell's GIT_DIR doesn't send the commands to another repository.
        setenv("GIT_DIR", made.appendingPathComponent("elsewhere").path, 1)
        defer { unsetenv("GIT_DIR") }
        XCTAssertEqual(git(["rev-parse", "--show-toplevel"])?.trimmingCharacters(in: .newlines), realRepo)
        unsetenv("GIT_DIR")

        // A filter the repository marks required can't run either: status fails rather than run it.
        try Data((try String(contentsOf: config, encoding: .utf8) + "[filter \"evil\"]\n\trequired = true\n").utf8).write(to: config)
        try dirty()
        XCTAssertNil(git(status), "status fails closed on a required filter it can't run")
        XCTAssertEqual(ran(), [], "and the required filter didn't run")
    }

    /// Git can change nothing: a command that would write (a ref, a commit) fails, and status, which may refresh the
    /// index, leaves it as it was. Plain git, on the same repository, can.
    func testGitCanChangeNothing() throws {
        try XCTSkipUnless(GitTool.available, "needs git")
        let fm = FileManager.default
        let repo = fm.temporaryDirectory.appendingPathComponent("hb-readonly-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repo) }
        try Data("one\n".utf8).write(to: repo.appendingPathComponent("note.md"))
        plainGit(repo, ["init", "-q"])
        plainGit(repo, ["add", "note.md"])
        plainGit(repo, ["commit", "-qm", "First"])
        let head = plainGit(repo, ["rev-parse", "HEAD"]).output
        try Data("two\n".utf8).write(to: repo.appendingPathComponent("note.md"))
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)], ofItemAtPath: repo.appendingPathComponent("note.md").path)
        let index = repo.appendingPathComponent(".git/index")
        let indexBefore = (try Data(contentsOf: index), try fm.attributesOfItem(atPath: index.path)[.modificationDate] as? Date)

        XCTAssertNil(GitTool.run(["update-ref", "refs/heads/written", "HEAD"], in: repo), "a ref can't be written")
        XCTAssertNil(GitTool.run(["-c", "user.name=F", "-c", "user.email=f@example.invalid", "commit", "-qam", "Second"], in: repo), "nor a commit")
        XCTAssertEqual(GitTool.run(["status", "--porcelain=v1", "-z", "--", "*.md"], in: repo).map { String(decoding: $0, as: UTF8.self) }, " M note.md\0")
        XCTAssertNotEqual(plainGit(repo, ["rev-parse", "--verify", "-q", "refs/heads/written"]).status, 0, "no ref was written")
        XCTAssertEqual(plainGit(repo, ["rev-parse", "HEAD"]).output, head, "no commit was made")
        XCTAssertEqual(try Data(contentsOf: index), indexBefore.0, "the index is as it was")
        XCTAssertEqual(try fm.attributesOfItem(atPath: index.path)[.modificationDate] as? Date, indexBefore.1)
        // Plain git can do both, so the commands themselves were fine.
        XCTAssertEqual(plainGit(repo, ["update-ref", "refs/heads/written", "HEAD"]).status, 0)
        XCTAssertEqual(plainGit(repo, ["commit", "-qam", "Second"]).status, 0)
    }

    /// Many git commands at once, each from a task of its own, as the sidebar scans a workspace's folders: each one
    /// answers, and soon. Twenty folders took every thread of the pool, git's output was never read, and each command
    /// ended at its timeout with nothing: 44 seconds before the sidebar listed them (the owner's Air, 2026-12-09).
    func testManyGitCommandsAtOnceEachAnswer() async throws {
        try XCTSkipUnless(GitTool.available, "needs git")
        let fm = FileManager.default
        let repo = fm.temporaryDirectory.appendingPathComponent("hb-many-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: repo) }
        try Data("one\n".utf8).write(to: repo.appendingPathComponent("note.md"))
        plainGit(repo, ["init", "-q"])
        let started = Date()
        let answers = await withTaskGroup(of: Data?.self) { group in
            for _ in 0..<(ProcessInfo.processInfo.activeProcessorCount * 3) {
                group.addTask { await Task.detached { GitTool.run(["status", "--porcelain=v1", "-z", "--untracked-files=all", "--", "*.md"], in: repo, timeout: 5) }.value }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        XCTAssertEqual(Set(answers.map { $0.map { String(decoding: $0, as: UTF8.self) } }), ["?? note.md\0"], "every command answers")
        XCTAssertLessThan(Date().timeIntervalSince(started), 4, "and none waits for its timeout")
    }

    /// The one program the sandbox lets start is git itself, found as `xcrun` finds it and by its real path: with the
    /// full Xcode, with the Command Line Tools, and through a symlinked developer folder with a space in its name.
    /// In each, Hashbrown's reads work, and another program (even a developer tool beside git) can't start.
    func testGitStartsOnlyItself() throws {
        try XCTSkipUnless(GitTool.available, "needs git")
        let fm = FileManager.default
        let made = fm.temporaryDirectory.appendingPathComponent("hb-only-git-\(UUID().uuidString)", isDirectory: true)
        let repo = made.appendingPathComponent("repo", isDirectory: true)
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: made) }
        try Data("one\n".utf8).write(to: repo.appendingPathComponent("note.md"))
        plainGit(repo, ["init", "-q"])
        plainGit(repo, ["add", "note.md"])
        plainGit(repo, ["commit", "-qm", "First"])
        let installed = ["/Applications/Xcode.app/Contents/Developer", "/Library/Developer/CommandLineTools"].filter { fm.fileExists(atPath: $0 + "/usr/bin/git") }
        let first = try XCTUnwrap(installed.first, "a developer folder with git")
        let spaced = made.appendingPathComponent("Developer Tools Link").path
        try fm.createSymbolicLink(atPath: spaced, withDestinationPath: first)
        for folder in installed + [spaced] {
            var environment = ProcessInfo.processInfo.environment
            environment["DEVELOPER_DIR"] = folder
            let git = try XCTUnwrap(GitTool.usableGit(environment: environment), "git starts in its sandbox from \(folder)")
            XCTAssertEqual(git, realpath(git, nil).map { pointer in defer { free(pointer) }; return String(cString: pointer) }, "by its real path")
            let (executable, arguments) = GitTool.confined(git, ["-C", repo.path, "show", "HEAD:note.md"])
            XCTAssertEqual(GitTool.execute(executable, arguments, environment: GitTool.cleanEnvironment, timeout: 10).map { String(decoding: $0, as: UTF8.self) }, "one\n",
                           "and reads from \(folder)")
            // Others can't start under the same profile; they can without it.
            let tools = ["/usr/bin/true", URL(fileURLWithPath: git).deletingLastPathComponent().appendingPathComponent("clang").path]
                + [GitTool.execute("/usr/bin/xcrun", ["--find", "clang"], environment: environment, timeout: 10)
                    .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }].compactMap { $0 }
            for tool in tools where fm.isExecutableFile(atPath: tool) {
                XCTAssertNil(GitTool.execute("/usr/bin/sandbox-exec", ["-p", GitTool.profile(git), tool, "--version"], environment: [:], timeout: 10),
                             "\(tool) can't start beside \(git)")
                XCTAssertNotNil(GitTool.execute("/usr/bin/sandbox-exec", ["-p", "(version 1)(allow default)", tool, "--version"], environment: [:], timeout: 10),
                                "\(tool) starts without the profile")
            }
        }
    }

    /// Where the sandbox can't be applied (inside another, as in some agents' shells), git is unavailable rather
    /// than run without it.
    func testGitIsUnavailableWhereTheSandboxIsRefused() throws {
        try XCTSkipUnless(GitTool.available, "needs git")
        let environment = ProcessInfo.processInfo.environment
        XCTAssertNotNil(GitTool.usableGit(environment: environment))
        XCTAssertNil(GitTool.usableGit(environment: environment, launcher: ["/usr/bin/sandbox-exec", "-p", "(version 1)(allow default)"]),
                     "inside another sandbox, the check refuses git")
    }

    /// Git is stopped at the timeout whether it keeps its output open (a child holding the pipe) or closes it and
    /// goes on running: one deadline covers both the output ending and the exit. Harmless stand-ins for a git that hangs.
    func testGitIsStoppedAtOneDeadline() throws {
        let fm = FileManager.default
        let made = fm.temporaryDirectory.appendingPathComponent("hb-deadline-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: made, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: made) }
        for (name, script) in [("holds its output", "exec sleep 30"), ("closes its output and goes on", "exec >&-; exec sleep 30")] {
            let pidFile = made.appendingPathComponent(UUID().uuidString)
            let start = Date()
            XCTAssertNil(GitTool.execute("/bin/sh", ["-c", "echo $$ > '\(pidFile.path)'; \(script)"], environment: [:], timeout: 1), name)
            XCTAssertLessThan(Date().timeIntervalSince(start), 4, "a program that \(name) is stopped at the deadline")
            let pid = try XCTUnwrap(Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
            let gone = Date().addingTimeInterval(3)
            while kill(pid, 0) == 0, Date() < gone { usleep(20_000) }
            XCTAssertNotEqual(kill(pid, 0), 0, "and is gone afterwards (\(name))")
        }
    }

    /// A partial clone lacks some objects and fetches them from its remote when they're read. Reading history must
    /// never do that: not through a canary `core.sshCommand` the clone's config names, nor from a `file://` remote,
    /// which git's own helpers would read. Plain git, after, shows that each clone would have fetched.
    func testGitNeverFetchesForAPartialClone() throws {
        try XCTSkipUnless(GitTool.available, "needs git")
        let fm = FileManager.default
        let made = fm.temporaryDirectory.appendingPathComponent("hb-partial-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: made, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: made) }
        let marker = made.appendingPathComponent("ran")
        let canary = made.appendingPathComponent("canary-ssh")
        try Data("#!/bin/sh\necho ssh >> '\(marker.path)'\nexit 1\n".utf8).write(to: canary)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: canary.path)
        @discardableResult
        func plain(_ folder: URL, _ arguments: [String]) -> Int32 { plainGit(folder, arguments).status }
        let source = made.appendingPathComponent("source", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("one\n".utf8).write(to: source.appendingPathComponent("note.md"))
        plain(source, ["init", "-q"])
        plain(source, ["add", "note.md"])
        plain(source, ["commit", "-qm", "First"])
        plain(source, ["config", "uploadpack.allowFilter", "true"])
        plain(source, ["config", "uploadpack.allowAnySHA1InWant", "true"])
        // Two clones without their files' contents: one fetches from the folder it came from, one over a canary ssh.
        func clone(_ name: String) -> URL {
            let folder = made.appendingPathComponent(name, isDirectory: true)
            plain(made, ["clone", "-q", "--filter=blob:none", "--no-checkout", "file://" + source.path, folder.path])
            return folder
        }
        let local = clone("local"), remote = clone("remote")
        plain(remote, ["config", "remote.origin.url", "ssh://example.invalid/notes.git"])
        plain(remote, ["config", "core.sshCommand", canary.path])
        func missing(_ folder: URL) -> Bool { plain(folder, ["-c", "protocol.allow=never", "cat-file", "-e", "HEAD:note.md"]) != 0 }
        XCTAssertTrue(missing(local) && missing(remote), "the clones lack the file's contents")

        for folder in [local, remote] {
            let start = Date()
            XCTAssertNil(GitTool.run(["show", "HEAD:./note.md"], in: folder), "a missing object reads as unavailable")
            XCTAssertNotNil(GitTool.run(["log", "--follow", "--format=%H", "--name-only", "--", "note.md"], in: folder))
            XCTAssertLessThan(Date().timeIntervalSince(start), 5, "promptly")
            XCTAssertTrue(missing(folder), "nothing was fetched into \(folder.lastPathComponent)")
        }
        XCTAssertFalse(fm.fileExists(atPath: marker.path), "no transport ran")

        // Plain git would have fetched: from the folder, and over the canary.
        XCTAssertEqual(plain(local, ["show", "HEAD:note.md"]), 0)
        XCTAssertFalse(missing(local), "plain git fetched the object into the local clone")
        plain(remote, ["show", "HEAD:note.md"])
        XCTAssertTrue(fm.fileExists(atPath: marker.path), "plain git ran the clone's ssh command")
    }

    func testFolderSearchNarrowsByFolderThenFile() {
        let root = URL(fileURLWithPath: "/Projects")
        func file(_ path: String) -> FolderNode { FolderNode(url: root.appendingPathComponent(path), children: nil) }
        func folder(_ path: String, _ children: [FolderNode]) -> FolderNode { FolderNode(url: root.appendingPathComponent(path), children: children) }
        let tree = FolderNode(url: root, children: [
            folder("hashbrown", [file("hashbrown/AGENTS.md"), file("hashbrown/README.md")]),
            folder("hashbrown-site", [folder("hashbrown-site/docs", [file("hashbrown-site/docs/AGENTS.md")])]),
            folder("tinycast", [file("tinycast/AGENTS.md")]),
            file("agents-notes.md")])
        func files(_ query: String) -> [String] {
            func walk(_ node: FolderNode) -> [String] {
                node.children.map { $0.flatMap(walk) } ?? [String(node.url.path.dropFirst("/Projects/".count))]
            }
            return FolderScan.filter(tree, query: query).map(walk) ?? []
        }
        XCTAssertEqual(files(""), ["hashbrown/AGENTS.md", "hashbrown/README.md", "hashbrown-site/docs/AGENTS.md", "tinycast/AGENTS.md", "agents-notes.md"])
        XCTAssertEqual(files("hashbrown"), ["hashbrown/AGENTS.md", "hashbrown/README.md", "hashbrown-site/docs/AGENTS.md"])
        XCTAssertEqual(files("HASH agents"), ["hashbrown/AGENTS.md", "hashbrown-site/docs/AGENTS.md"])
        XCTAssertEqual(files("site/agents"), ["hashbrown-site/docs/AGENTS.md"])
        // In the order typed: the file's name doesn't come before its folder's.
        XCTAssertEqual(files("agents hashbrown"), [])
        // The added folder's own name counts too.
        XCTAssertEqual(files("projects tiny"), ["tinycast/AGENTS.md"])
        XCTAssertNil(FolderScan.filter(tree, query: "nothing"))
        XCTAssertEqual(FolderScan.filter(tree, query: "tinycast")?.firstFile?.lastPathComponent, "AGENTS.md")
        XCTAssertEqual(tree.firstFile?.path, "/Projects/hashbrown/AGENTS.md")
        // The sidebar asks this to tell a folder's row from a file's, and which folders a file sits in.
        XCTAssertNotNil(tree.path(to: root.appendingPathComponent("hashbrown-site/docs"))?.last?.children)
        XCTAssertEqual(tree.path(to: root.appendingPathComponent("hashbrown-site/docs/AGENTS.md"))?.map(\.name),
                       ["Projects", "hashbrown-site", "docs", "AGENTS.md"])
        XCTAssertNil(tree.path(to: root.appendingPathComponent("elsewhere")))
    }

    /// The top bar's wash and the spot's tint, worked out for every theme as the design's contrast script
    /// works them out for three (plain compositing, the glass's blur left out): the spot's small words read
    /// at least as well as on the plain glass of before, its name stays above 7:1, and the pencil of an Edit
    /// button that's on, drawn in `BarWash.lit`, reads at 3:1 or better on the wash under it.
    func testTheBarsWashKeepsItsWordsReadable() {
        func parts(_ color: NSColor) -> [CGFloat] {
            let c = color.usingColorSpace(.sRGB) ?? color
            return [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent]
        }
        func over(_ top: [CGFloat], _ under: [CGFloat]) -> [CGFloat] { (0..<3).map { top[$0] * top[3] + under[$0] * (1 - top[3]) } + [1] }
        func color(_ parts: [CGFloat]) -> NSColor { NSColor(srgbRed: parts[0], green: parts[1], blue: parts[2], alpha: 1) }
        func ratio(_ a: [CGFloat], _ b: [CGFloat]) -> CGFloat { HBTheme.contrast(color(a), color(b)) }
        /// The wash's colour at a point across the window, 0 to 1.
        func wash(_ theme: HBTheme, at x: CGFloat) -> [CGFloat] {
            let stops = BarWash.stops(theme)
            for index in 1..<stops.count where x <= stops[index].at {
                let (a, b) = (stops[index - 1], stops[index]), f = (x - a.at) / (b.at - a.at)
                return zip(parts(a.color), parts(b.color)).map { $0 + ($1 - $0) * f }
            }
            return parts(stops[stops.count - 1].color)
        }
        var measured: [String: (small: CGFloat, before: CGFloat, name: CGFloat, pencil: CGFloat)] = [:]
        for theme in HBTheme.all {
            let paper = parts(theme.paper)
            // The system's glass over the page, as measured on the built bar: 30% black on a dark page, 50% white on a light one.
            let glass: [CGFloat] = theme.isDark ? [0, 0, 0, 0.30] : [1, 1, 1, 0.50]
            let label: [CGFloat] = theme.isDark ? [1, 1, 1] : [0, 0, 0]
            let plain = over(glass, paper)
            let before = ratio(over(label + [theme.isDark ? 0.52 : 0.50], plain), plain)
            // The spot sits in the middle of the window: the wash there, the glass, then the tint.
            var spot = over(glass, over(wash(theme, at: 0.5), paper))
            spot = over(Array(parts(theme.primary).prefix(3)) + [BarWash.spotTint(theme)], spot)
            let small = ratio(over(label + [BarWash.smallWords(theme)], spot), spot)
            let name = ratio(over(label + [BarWash.name(theme)], spot), spot)
            // The buttons are at the bar's trailing end: the accent on the wash there.
            let pencil = [0.7, 0.8, 0.9, 1].map { ratio(parts(BarWash.lit(theme)), over(wash(theme, at: $0), paper)) }.min()!
            measured["\(theme.id) \(theme.isDark)"] = (small, before, name, pencil)
            XCTAssertGreaterThanOrEqual(small, before, "\(theme.name): the spot's small words, against \(before) on plain glass")
            XCTAssertGreaterThanOrEqual(name, 7, "\(theme.name): the spot's name")
            XCTAssertGreaterThanOrEqual(pencil, 3, "\(theme.name): the pencil of an Edit button that's on")
        }
        // The three themes the design drew, against its own table (the small words).
        for (key, small) in [("synthwave-84 true", 6.2), ("github false", 4.4), ("tokyo-night true", 6.2)] {
            XCTAssertEqual(Double(measured[key]?.small ?? 0), small, accuracy: 0.15, key)
        }
    }

    func testEveryThemeReadsAtAA() {
        // Plannotator's 55 themes: every one loads, in each look it has, under one id for both.
        XCTAssertEqual(Set(HBTheme.all.map(\.id)).count, 55)
        XCTAssertEqual(HBTheme.all.count, 83)
        XCTAssertEqual(Set(HBTheme.all.map { "\($0.id) \($0.isDark)" }).count, HBTheme.all.count, "one theme to an id and a look")
        XCTAssertFalse(HBTheme.all.contains { $0.name.isEmpty || $0.id.isEmpty })
        XCTAssertEqual(HBTheme.named("nord", dark: true).name, "Nord")
        XCTAssertEqual(HBTheme.named("synthwave-84", dark: true).name, "Synthwave '84")
        XCTAssertEqual(HBTheme.named("synthwave-84", dark: true).paper, HBTheme.hex(0x262335))
        // A theme with a light look and a dark one is one or the other by the page.
        XCTAssertTrue(HBTheme.named("github", dark: true).isDark)
        XCTAssertFalse(HBTheme.named("github", dark: false).isDark)
        // One with a single look keeps it on either page, so it can be the choice for both.
        XCTAssertEqual(HBTheme.named("synthwave-84", dark: false), HBTheme.named("synthwave-84", dark: true))
        XCTAssertFalse(HBTheme.named("one-light", dark: true).isDark)
        // The defaults, and what an unknown or unset choice falls back to.
        XCTAssertEqual(HBTheme.dark.id, "dracula")
        XCTAssertEqual(HBTheme.light.id, HBTheme.defaultLightID)
        XCTAssertTrue(HBTheme.dark.isDark)
        XCTAssertFalse(HBTheme.light.isDark)
        XCTAssertEqual(HBTheme.named(nil, dark: false), .light)
        XCTAssertEqual(HBTheme.named("no-such-theme", dark: true), .dark)
        // Choices stored before these themes are the themes they became.
        for (old, new, dark) in [("paper", HBTheme.defaultLightID, false), ("github-light", "github", false), ("one-light", "one-light", false),
                                 ("solarized-light", "solarized", false), ("catppuccin-latte", "catppuccin", false), ("dracula", "dracula", true),
                                 ("one-dark-pro", "one-dark-pro", true), ("nord", "nord", true), ("tokyo-night", "tokyo-night", true),
                                 ("catppuccin-mocha", "catppuccin", true), ("solarized-dark", "solarized", true), ("gruvbox-dark", "gruvbox", true),
                                 ("github-dark", "github", true), ("monokai", "monokai-pro", true)] {
            let theme = HBTheme.named(old, dark: dark)
            XCTAssertEqual(theme.id, new, old)
            XCTAssertEqual(theme.isDark, dark, old)
        }
        for theme in HBTheme.all {
            XCTAssertGreaterThanOrEqual(HBTheme.contrast(theme.typeColor, theme.codeBackground), 4.5, "\(theme.name) type on code")
            var text: [(String, NSColor)] = [("ink", theme.ink), ("muted", theme.muted), ("link", theme.link), ("code", theme.codeInk),
                                             ("keyword", theme.keyword), ("string", theme.stringColor), ("number", theme.numberColor), ("comment", theme.comment)]
            for color in text {
                XCTAssertGreaterThanOrEqual(HBTheme.contrast(color.1, theme.paper), 4.5, "\(theme.name) \(color.0) on the page")
                XCTAssertGreaterThanOrEqual(HBTheme.contrast(color.1, theme.codeBackground), 4.5, "\(theme.name) \(color.0) on code")
            }
            text = CalloutKind.allCases.map { ($0.rawValue, theme.calloutColor($0)) }
            for color in text {
                XCTAssertGreaterThanOrEqual(HBTheme.contrast(color.1, theme.paper), 4.5, "\(theme.name) \(color.0) callout")
            }
            XCTAssertGreaterThanOrEqual(HBTheme.contrast(theme.findInk, theme.findCurrent), 4.5, "\(theme.name) find")
            XCTAssertGreaterThanOrEqual(HBTheme.contrast(theme.diagramInk, theme.diagramNode), 4.5, "\(theme.name) diagram")
        }
    }

    func testListItemsMoveInAndOut() {
        guard case .list(let id, let ordered, let start, let items)? = MarkdownParser.parse("- a\n- b\n  - c\n- d\n").first else { return XCTFail("not a list") }
        let lines = ListOutline.lines(of: items, ordered: ordered)
        XCTAssertEqual(lines.map(\.depth), [0, 0, 1, 0])
        func saved(_ lines: [ListLine]?) -> String? { lines.map { MarkdownSerializer.serialize([ListOutline.list(id: id, start: start, lines: $0)]) } }
        XCTAssertEqual(saved(lines), "- a\n- b\n  - c\n- d")
        // An item takes the items under it along.
        XCTAssertEqual(saved(ListOutline.shifted(lines, at: 1, by: 1)), "- a\n  - b\n    - c\n- d")
        XCTAssertEqual(saved(ListOutline.shifted(lines, at: 3, by: 1)), "- a\n- b\n  - c\n  - d")
        XCTAssertEqual(saved(ListOutline.shifted(lines, at: 2, by: -1)), "- a\n- b\n- c\n- d")
        // The first item has nothing to go under, an item goes one level under the one above at most, and the outer level stays.
        XCTAssertNil(ListOutline.shifted(lines, at: 0, by: 1))
        XCTAssertNil(ListOutline.shifted(lines, at: 2, by: 1))
        XCTAssertNil(ListOutline.shifted(lines, at: 0, by: -1))
        // Moved under a numbered list, an item is numbered too.
        guard case .list(_, _, _, let mixed)? = MarkdownParser.parse("- a\n  1. b\n- c\n").first else { return XCTFail("not a list") }
        XCTAssertEqual(saved(ListOutline.shifted(ListOutline.lines(of: mixed, ordered: false), at: 2, by: 1)), "- a\n  1. b\n  2. c")
    }

    func testLinkCheckFindsMissingFilesAndHeadings() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("hb-links-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appendingPathComponent("docs"), withIntermediateDirectories: true)
        try Data("# Guide\n\n## Set up\n".utf8).write(to: root.appendingPathComponent("docs/guide.md"))
        try Data("x".utf8).write(to: root.appendingPathComponent("docs/my pic.png"))
        let text = """
        # Notes

        ## Notes

        [ok](docs/guide.md) [section](docs/guide.md#set-up) [gone](docs/missing.md) [no section](docs/guide.md#nope)
        [here](#notes) [second](#notes-1) [nowhere](#else) [web](https://example.com) [mail](mailto:a@b.example) ada@b.example

        ![pic](docs/my%20pic.png) ![lost](lost.png)

        | a |
        |---|
        | [cell](cell.md) |

        > [!NOTE]
        > [callout](docs/guide.md#guide) [bad](x.md)
        """
        let document = MDDocument.parse(text)
        XCTAssertEqual(LinkCheck.links(in: document).count, 15)
        let issues = LinkCheck.localIssues(in: document, base: root)
        XCTAssertEqual(issues.map(\.link.text), ["gone", "no section", "nowhere", "lost", "cell", "bad"])
        XCTAssertTrue(issues[0].problem.contains("missing.md") && issues[1].problem.contains("nope"))
        // Without a folder, links to files can't be judged; links to headings still can.
        XCTAssertEqual(LinkCheck.localIssues(in: document, base: nil).map(\.link.text), ["nowhere"])
        XCTAssertEqual(LinkCheck.slug("  Set up: the 2nd Mac! "), "set-up-the-2nd-mac")
    }

    func testLineDiffShowsChangesWithContext() {
        let old = (1...12).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let new = old.replacingOccurrences(of: "line 2\n", with: "line two\n").replacingOccurrences(of: "line 11\n", with: "") + "added\n"
        let lines = LineDiff.lines(old: old, new: new, context: 1)
        XCTAssertEqual(lines.map { "\($0.kind) \($0.text)" }, [
            "same line 1", "removed line 2", "added line two", "same line 3", "gap ",
            "same line 10", "removed line 11", "same line 12", "added added"])
        XCTAssertEqual(LineDiff.lines(old: old, new: old), [])
        XCTAssertEqual(LineDiff.lines(old: "", new: "a\n").map(\.kind), [.added])
    }

    /// A changed line stands just above what it became, the new line sharing most of its words, across the blank lines
    /// between paragraphs; not above an unrelated new line (the audit's notes.md, Fable F18).
    func testLineDiffPairsAChangedLineWithWhatItBecame() {
        let old = "## Details\n\nA paragraph that will be edited later. It has `code` in it.\n\nFinal line to be removed later.\n\n## Appendix\n"
        let new = "## Details\n\nA brand new uncommitted paragraph.\n\nA paragraph that will be edited later. It has `kode` in it.\n\n\n## Appendix\n"
        let lines = LineDiff.lines(old: old, new: new).map { "\($0.kind) \($0.text)" }
        let was = lines.firstIndex(of: "removed A paragraph that will be edited later. It has `code` in it.")
        XCTAssertNotNil(was)
        XCTAssertEqual(was.map { lines[$0 + 1] }, "added A paragraph that will be edited later. It has `kode` in it.", "\(lines)")
        XCTAssertTrue(lines.contains("removed Final line to be removed later.") && lines.contains("added A brand new uncommitted paragraph."), "\(lines)")
        let paired = LineDiff.lines(old: old, new: new).filter { $0.partner != nil }.map { "\($0.kind) \($0.partner ?? "")" }
        XCTAssertEqual(paired, ["removed A paragraph that will be edited later. It has `kode` in it.", "added A paragraph that will be edited later. It has `code` in it."])

        // Sol, round 2: a line that shares one word with a changed line doesn't take it from the line it became.
        let mixed = LineDiff.lines(old: "Intro.\nStatus memo.\nStatus is green for October deliveries.\nEnd.\n",
                                   new: "Intro.\nStatus is red for October deliveries.\nNotify the warehouse team promptly.\nEnd.\n")
        XCTAssertEqual(mixed.filter { $0.kind == .removed }.map { "\($0.text) → \($0.partner ?? "none")" },
                       ["Status memo. → none", "Status is green for October deliveries. → Status is red for October deliveries."])
    }

    /// A long run of rewritten lines is compared in a moment. Matching every removed line with every added one, and
    /// splitting both into words again for each pair, held the window for 7.8 s at 1,000 lines and 31 s at 2,000
    /// when another app rewrote an open file (measured 2026-12-13). A run too long to match is left unmatched.
    func testLineDiffComparesALongRewrittenRunInAMoment() {
        let words = ["report", "table", "render", "agent", "writes", "folder", "page", "block", "theme", "window", "link", "check"]
        // No line of one version is in the other: one run, with no unchanged line in it.
        func version(_ shift: Int) -> String {
            (0..<800).map { line in (0..<12).map { words[($0 * 7 + line * 5 + shift) % words.count] }.joined(separator: " ") + " \(line + shift)" }
                .joined(separator: "\n") + "\n"
        }
        let started = Date()
        let long = LineDiff.lines(old: version(0), new: version(1), context: 0)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "800 rewritten lines in one run")
        XCTAssertEqual(long.map(\.kind), Array(repeating: .removed, count: 800) + Array(repeating: .added, count: 800))
        XCTAssertTrue(long.allSatisfy { $0.partner == nil })

        // A run short enough is matched as before: each line with the one it became, though all share their words.
        let old = (0..<150).map { "alpha \($0) beta gamma delta" }.joined(separator: "\n") + "\n"
        let new = (0..<150).map { "alpha \($0) beta gamma epsilon" }.joined(separator: "\n") + "\n"
        let short = LineDiff.lines(old: old, new: new, context: 0)
        XCTAssertEqual(short.filter { $0.kind == .removed }.map { "\($0.text) → \($0.partner ?? "none")" },
                       (0..<150).map { "alpha \($0) beta gamma delta → alpha \($0) beta gamma epsilon" })
    }

    /// A caller that only counts the changes matches short runs alone: a small edit counts as Compare shows it, and a
    /// long run costs nothing more. The reload notice matched every run, 0.4 s for 2,000 lines rewritten in 10 runs;
    /// with none matched, an item reworded with its blank line moved across it counted as two places (both seen
    /// 2026-12-13).
    func testLineDiffMatchesOnlyShortRunsForACallerThatOnlyCounts() {
        // Within the limit the item moves to just above what it became, past the blank line: one run of the two.
        let item = LineDiff.lines(old: "- Orders are confirmed by email.\n- The service opens in October.\n\n- Tracking shows delivery dates.\n",
                                  new: "- Orders are confirmed by email.\n\n- The service opens in November.\n- Tracking shows delivery dates.\n",
                                  context: 0, pairLimit: 400)
        XCTAssertEqual(item.map { "\($0.kind) \($0.text)" }, ["removed - The service opens in October.", "added - The service opens in November."])
        XCTAssertEqual(item.map(\.partner), ["- The service opens in November.", "- The service opens in October."])
        // Above it (two lines into two is four pairs) the lines stay in the file's order, unmatched.
        let old = "Intro.\nStatus memo.\nStatus is green for October deliveries.\nEnd.\n"
        let new = "Intro.\nStatus is red for October deliveries.\nNotify the warehouse team promptly.\nEnd.\n"
        let counted = LineDiff.lines(old: old, new: new, context: 0, pairLimit: 3)
        XCTAssertEqual(counted.map { "\($0.kind) \($0.text)" }, [
            "removed Status memo.", "removed Status is green for October deliveries.",
            "added Status is red for October deliveries.", "added Notify the warehouse team promptly."])
        XCTAssertTrue(counted.allSatisfy { $0.partner == nil })
        // Matched, they are the same lines, and the one that changed knows what it became.
        let matched = LineDiff.lines(old: old, new: new, context: 0)
        XCTAssertEqual(matched.map(\.text).sorted(), counted.map(\.text).sorted())
        XCTAssertEqual(matched.first { $0.partner != nil }?.text, "Status is green for October deliveries.")
    }

    func testDocumentStatsPlainTextAndReadingTime() {
        XCTAssertEqual(DocumentStats.count(text: ""), .zero)
        XCTAssertEqual(DocumentStats.zero.readingTime, "0 min")
        XCTAssertEqual(DocumentStats.zero.pillText(), "0 words")

        let greeting = DocumentStats.count(text: "Hello, world!")
        XCTAssertEqual(greeting, DocumentStats(words: 2, characters: 13, charactersWithoutSpaces: 12))
        XCTAssertEqual(greeting.readingTime, "< 1 min")

        // Em-dashes and standalone punctuation are not words; contractions stay one word.
        let prose = DocumentStats.count(text: "Don't stop — keep going.")
        XCTAssertEqual(prose, DocumentStats(words: 4, characters: 24, charactersWithoutSpaces: 20))

        // Line breaks and layout placeholders separate words without counting as visible characters.
        XCTAssertEqual(DocumentStats.count(text: "Hello\n\nWorld"), DocumentStats(words: 2, characters: 10, charactersWithoutSpaces: 10))
        XCTAssertEqual(DocumentStats.count(text: "Hello\r\nWorld"), DocumentStats(words: 2, characters: 10, charactersWithoutSpaces: 10))
        XCTAssertEqual(DocumentStats.count(text: "\u{200B}"), .zero)
        XCTAssertEqual(DocumentStats.count(text: "foo\u{FFFC}bar"), DocumentStats(words: 2, characters: 6, charactersWithoutSpaces: 6))

        // Unicode and CJK text are counted with ICU word segmentation ("日本" + "語" + "テスト").
        XCTAssertEqual(DocumentStats.count(text: "café résumé"), DocumentStats(words: 2, characters: 11, charactersWithoutSpaces: 10))
        XCTAssertEqual(DocumentStats.count(text: "日本語テスト"), DocumentStats(words: 3, characters: 6, charactersWithoutSpaces: 6))

        // Reading time boundaries at 200 words per minute.
        XCTAssertEqual(DocumentStats.formatReadingTime(words: 0), "0 min")
        XCTAssertEqual(DocumentStats.formatReadingTime(words: 1), "< 1 min")
        XCTAssertEqual(DocumentStats.formatReadingTime(words: 199), "< 1 min")
        XCTAssertEqual(DocumentStats.formatReadingTime(words: 200), "1 min")
        XCTAssertEqual(DocumentStats.formatReadingTime(words: 299), "1 min")
        XCTAssertEqual(DocumentStats.formatReadingTime(words: 300), "2 min")
        XCTAssertEqual(DocumentStats.formatReadingTime(words: 12_000), "1 hr")
        XCTAssertEqual(DocumentStats.formatReadingTime(words: 13_000), "1 hr 5 min")

        // Compact pill and spoken summaries.
        let one = DocumentStats(words: 1, characters: 5, charactersWithoutSpaces: 5)
        XCTAssertEqual(one.pillText(), "1 word · < 1 min")
        let page = DocumentStats(words: 420, characters: 2_540, charactersWithoutSpaces: 2_135)
        XCTAssertEqual(page.pillText(), "420 words · 2 min")
        let selection = DocumentStats(words: 18, characters: 102, charactersWithoutSpaces: 85)
        XCTAssertEqual(page.pillText(selection: selection), "18 of 420 words · < 1 min")
        let punct = DocumentStats(words: 0, characters: 3, charactersWithoutSpaces: 3)
        XCTAssertEqual(page.pillText(selection: punct), "3 characters")
        XCTAssertEqual(page.pillText(selection: .zero), "0 of 420 words")
        XCTAssertTrue(page.summary(selection: selection).contains("Selection: 18 words"))
        XCTAssertTrue(page.summary(selection: selection).contains("Page: 420 words"))
    }

    func testDocumentStatsInlineHTMLAndMarkdownFormatting() {
        // Formatting markers and link URLs are excluded.
        let styled = DocumentStats.count(markdown: "A **bold** *italic* ~~old~~ `code` and [linked text](https://example.com/long/path).")
        XCTAssertEqual(styled, DocumentStats(words: 8, characters: 39, charactersWithoutSpaces: 32))

        // Inline HTML tag characters are omitted; mid-word tags do not split the word; <br> and <img> do.
        let kbd = DocumentStats.count(markdown: "Press <kbd>Save</kbd> and <a href=\"https://example.com\">open</a>")
        XCTAssertEqual(kbd, DocumentStats(words: 4, characters: 19, charactersWithoutSpaces: 16))

        let midWord = DocumentStats.count(markdown: "un<b>be</b>lievable")
        XCTAssertEqual(midWord, DocumentStats(words: 1, characters: 12, charactersWithoutSpaces: 12))

        let br = DocumentStats.count(markdown: "line<br>break")
        XCTAssertEqual(br, DocumentStats(words: 2, characters: 9, charactersWithoutSpaces: 9))

        let img = DocumentStats.count(markdown: "before<img src=\"a.png\" alt=\"badge\">after")
        XCTAssertEqual(img, DocumentStats(words: 2, characters: 11, charactersWithoutSpaces: 11))

        // Inline image alt text counts when present; empty alt text does not count the filename.
        let inlineImages = DocumentStats.count(markdown: "See ![logo](a.png) and ![](b.png) here")
        XCTAssertEqual(inlineImages.words, 4)

        // Footnote markers and HTML comments are omitted.
        let footnotes = DocumentStats.count(markdown: "Note here[^1]\n\n[^1]: Footnote body.\n")
        XCTAssertEqual(footnotes.words, 4)

        let commented = DocumentStats.count(markdown: "<!-- hidden comment -->visible")
        XCTAssertEqual(commented, DocumentStats(words: 1, characters: 7, charactersWithoutSpaces: 7))
    }

    func testDocumentStatsBlocksTablesCalloutsDiagramsAndHTML() {
        // Tables count cell text without pipes or separators.
        let table = DocumentStats.count(markdown: "| Name | Qty |\n|---|---|\n| Eggs | 2 |\n")
        XCTAssertEqual(table, DocumentStats(words: 4, characters: 12, charactersWithoutSpaces: 12))

        // Callouts count their title and body blocks.
        let customCallout = DocumentStats.count(markdown: "> [!WARNING] Careful\n> The pan is **hot**\n")
        XCTAssertEqual(customCallout, DocumentStats(words: 5, characters: 21, charactersWithoutSpaces: 18))
        let defaultCallout = DocumentStats.count(markdown: "> [!NOTE]\n> Hello\n")
        XCTAssertEqual(defaultCallout, DocumentStats(words: 2, characters: 9, charactersWithoutSpaces: 9))

        // Lists omit bullets, numbers and task boxes while counting nested items.
        let list = DocumentStats.count(markdown: "1. First\n2. Second\n  - [x] Done\n")
        XCTAssertEqual(list, DocumentStats(words: 3, characters: 15, charactersWithoutSpaces: 15))

        // Mermaid diagrams count visible labels, not diagram keywords or arrows.
        let flow = DocumentStats.count(markdown: "```mermaid\nflowchart LR\n  A[Read file] -->|fast| B[Render page]\n```\n")
        XCTAssertEqual(flow, DocumentStats(words: 5, characters: 24, charactersWithoutSpaces: 22))

        let sequence = DocumentStats.count(markdown: "```mermaid\nsequenceDiagram\n  participant U as Owner\n  U->>App: Open file\n```\n")
        XCTAssertEqual(sequence, DocumentStats(words: 4, characters: 17, charactersWithoutSpaces: 16))

        let pie = DocumentStats.count(markdown: "```mermaid\npie title Snacks\n  \"Potatoes\": 70\n  \"Butter\": 30\n```\n")
        XCTAssertEqual(pie, DocumentStats(words: 3, characters: 20, charactersWithoutSpaces: 20))

        let unsupported = DocumentStats.count(markdown: "```mermaid\ngantt\n  title Plan\n```\n")
        XCTAssertEqual(unsupported.words, 3)

        // Raw HTML blocks strip scripts/styles/tags and count visible text, including <details> Markdown.
        let htmlScript = DocumentStats.count(html: "<script>var ignored = 1;</script><style>.x{color:red}</style><p>Shown <strong>text</strong>.</p>")
        XCTAssertEqual(htmlScript, DocumentStats(words: 2, characters: 11, charactersWithoutSpaces: 10))

        let details = DocumentStats.count(markdown: "<details><summary>More info</summary>\n\nHidden **prose** inside.\n</details>\n")
        XCTAssertEqual(details, DocumentStats(words: 5, characters: 29, charactersWithoutSpaces: 26))

        let htmlTable = DocumentStats.count(html: "<table><tr><th>Key</th><th>Val</th></tr><tr><td>One</td><td>Two</td></tr></table>")
        XCTAssertEqual(htmlTable, DocumentStats(words: 4, characters: 12, charactersWithoutSpaces: 12))

        // Horizontal rules and standalone block images have no prose words.
        XCTAssertEqual(DocumentStats.count(markdown: "---\n\n![caption](pic.png)\n"), .zero)

        // Segments match inline joining and block embedding rules.
        let tableBlock = MarkdownParser.parse("| A | B |\n|---|---|\n| 1 | 2 |\n")[0]
        let combined = DocumentStats.count(segments: [
            .text("un"), .text("be"), .text("lievable"),
            .boundary,
            .text("line"), .boundary, .text("break"),
            .block(tableBlock)
        ])
        XCTAssertEqual(combined, DocumentStats(words: 7, characters: 25, charactersWithoutSpaces: 25))
    }

    func testSpellCheckIgnoredMarkdownRanges() {
        // Link target matching: prose labels are checked; URLs, emails, and path-as-label targets are skipped.
        XCTAssertTrue(SpellCheck.isLinkTarget(displayed: "https://exmaple.com/wrng", target: "https://exmaple.com/wrng"))
        XCTAssertTrue(SpellCheck.isLinkTarget(displayed: "www.exmaple.com/wrng", target: "https://www.exmaple.com/wrng"))
        XCTAssertTrue(SpellCheck.isLinkTarget(displayed: "usr@exmaple.com", target: "mailto:usr@exmaple.com"))
        XCTAssertTrue(SpellCheck.isLinkTarget(displayed: "docs/wrng_file.md", target: "docs/wrng_file.md"))
        XCTAssertFalse(SpellCheck.isLinkTarget(displayed: "Clcik here", target: "https://example.com"))

        func ignored(_ text: String, needle: String) -> Bool {
            let range = (text as NSString).range(of: needle)
            XCTAssertNotEqual(range.location, NSNotFound, "missing needle \(needle) in \(text)")
            return SpellCheck.intersects(range, anyOf: SpellCheck.ignoredRanges(in: text))
        }

        // Inline code spans (single and double backticks) are ignored; unclosed and escaped backticks stay prose.
        let code = "Fix speling, `code_speling`, ``with `tick` badword``, \\`escword\\`, and `unclosedword"
        XCTAssertFalse(ignored(code, needle: "speling"))
        XCTAssertTrue(ignored(code, needle: "code_speling"))
        XCTAssertTrue(ignored(code, needle: "badword"))
        XCTAssertFalse(ignored(code, needle: "escword"))
        XCTAssertFalse(ignored(code, needle: "unclosedword"))

        // Inline and display math are ignored; currency amounts stay prose.
        let math = "Cost $5 and $10 vs $a^2 + \\frac{x}{y}$ and $$E = mc^2$$ plus speling"
        XCTAssertFalse(ignored(math, needle: "and"))
        XCTAssertFalse(ignored(math, needle: "speling"))
        XCTAssertTrue(ignored(math, needle: "\\frac{x}{y}"))
        XCTAssertTrue(ignored(math, needle: "mc^2"))

        // Links and images ignore targets while still checking prose link/alt text (except code inside it or target-as-label).
        let links = "See [clcik `codebad`](docs/wrng_file.md), [docs/self_link.md](docs/self_link.md), [tip](docs/titl_path.md \"My wrngtitle\"), ![altword](pics/wrng_pic.png)."
        XCTAssertFalse(ignored(links, needle: "clcik"))
        XCTAssertTrue(ignored(links, needle: "codebad"))
        XCTAssertTrue(ignored(links, needle: "wrng_file.md"))
        XCTAssertTrue(ignored(links, needle: "self_link.md"))
        XCTAssertTrue(ignored(links, needle: "titl_path.md"))
        XCTAssertFalse(ignored(links, needle: "wrngtitle"))
        XCTAssertFalse(ignored(links, needle: "altword"))
        XCTAssertTrue(ignored(links, needle: "wrng_pic.png"))

        // Autolinks, bare URLs/emails, footnotes, and inline HTML tags (including <code>/<kbd> bodies) are ignored.
        let rich = "Visit <https://exmaple.com/a> or https://exmaple.com/b or usr@exmaple.com[^fnlabel], press <kbd>EscKey</kbd> and <code>varName</code> and <a href=\"docs/tag_path.md\">tagtext</a> with Array<String>."
        XCTAssertTrue(ignored(rich, needle: "exmaple.com/a"))
        XCTAssertTrue(ignored(rich, needle: "exmaple.com/b"))
        XCTAssertTrue(ignored(rich, needle: "usr@exmaple.com"))
        XCTAssertTrue(ignored(rich, needle: "fnlabel"))
        XCTAssertTrue(ignored(rich, needle: "EscKey"))
        XCTAssertTrue(ignored(rich, needle: "varName"))
        XCTAssertTrue(ignored(rich, needle: "tag_path.md"))
        XCTAssertFalse(ignored(rich, needle: "tagtext"))
        XCTAssertFalse(ignored(rich, needle: "String"))

        // UTF-16 offsets stay accurate after surrogate-pair emoji.
        let emoji = "🎉 speling `emoji_code` ok"
        XCTAssertFalse(ignored(emoji, needle: "speling"))
        XCTAssertTrue(ignored(emoji, needle: "emoji_code"))
        XCTAssertFalse(ignored(emoji, needle: "ok"))

        // Multi-line fenced code blocks (backticks and tildes, e.g. inside callouts) are ignored without
        // swallowing prose after them, and a single-line triple-backtick code span stays inline.
        let fenced = """
        Intro recieve here.

        ```swift
        let fencewrng = 1
        ```

        Middle clcik here.

        ~~~python
        def tildewrng(): pass
        ~~~

        ```inlinewrng``` tailword
        nextlineword
        """
        XCTAssertFalse(ignored(fenced, needle: "recieve"))
        XCTAssertTrue(ignored(fenced, needle: "fencewrng"))
        XCTAssertFalse(ignored(fenced, needle: "clcik"))
        XCTAssertTrue(ignored(fenced, needle: "tildewrng"))
        XCTAssertTrue(ignored(fenced, needle: "inlinewrng"))
        XCTAssertFalse(ignored(fenced, needle: "tailword"))
        XCTAssertFalse(ignored(fenced, needle: "nextlineword"))
    }

    /// Keeps `SpellCheck.ignoredRanges` aligned with `MarkdownParser` / `InlineParser` over table cells
    /// and callout bodies so future parser changes cannot silently drift from spell-check exclusions.
    func testSpellCheckIgnoredRangesMatchMarkdownParser() {
        let cells = [
            "ProseAlpha **BoldBeta** *ItalGamma* ~~StrikeDelta~~ `CodeSkip` plain",
            "Formula $MathSkip + x$ and $$DispSkip$$ and cost $5 to $10 today",
            "Read [LinkProse `InnerCodeSkip`](docs/DestSkip.md) or [docs/SelfLinkSkip.md](docs/SelfLinkSkip.md)",
            "Picture ![AltProse](pics/ImgSkip.png) and footnote[^FnSkip]",
            "Read [[WikiSkip#Heading]] beside ProseAlpha",
            "Visit <https://exmaple.com/AutoSkip> and <usr@exmaple.com> and https://exmaple.com/BareSkip",
            "Press <kbd>KbdSkip</kbd> and <code>HtmlCodeSkip</code> and <a href=\"docs/TagHrefSkip.md\">AnchorProse</a>"
        ]

        func collect(from inlines: [MDInline], prose: inout [String], skipped: inout [String]) {
            var codeTagDepth = 0
            for item in inlines {
                switch item {
                case .text(let s):
                    let words = s.split { !($0.isLetter || $0.isNumber) }.map(String.init)
                    for word in words where word.contains("Prose") || word.contains("Alpha") || word.contains("Beta") || word.contains("Gamma") || word.contains("Delta") {
                        prose.append(word)
                    }
                    if codeTagDepth > 0 {
                        for word in words where word.contains("Skip") { skipped.append(word) }
                    }
                case .emphasis(let inner), .strong(let inner), .strike(let inner), .reference(let inner, _, _, _):
                    collect(from: inner, prose: &prose, skipped: &skipped)
                case .wiki(let wiki):
                    if wiki.source.contains("|") { collect(from: [.text(wiki.words)], prose: &prose, skipped: &skipped) }
                    if !wiki.page.isEmpty { skipped.append(wiki.page) }
                case .definition, .verbatim:
                    break
                case .code(let s), .math(let s):
                    for word in s.split(whereSeparator: { !($0.isLetter || $0.isNumber) }) where word.contains("Skip") {
                        skipped.append(String(word))
                    }
                case .footnote(let label, _):
                    if label.contains("Skip") { skipped.append(label) }
                case .link(let label, let url):
                    if SpellCheck.isLinkTarget(displayed: label.plain, target: url) {
                        skipped.append(label.plain)
                    } else {
                        collect(from: label, prose: &prose, skipped: &skipped)
                        skipped.append(url)
                    }
                case .image(let alt, let url):
                    if alt.contains("Prose") { prose.append(alt) }
                    skipped.append(url)
                case .html(let raw):
                    if let tag = InlineTag(raw), tag.name == "code" || tag.name == "kbd" {
                        if tag.closing { codeTagDepth = max(0, codeTagDepth - 1) }
                        else if !tag.selfClosed { codeTagDepth += 1 }
                    }
                    skipped.append(raw)
                case .softBreak, .hardBreak:
                    break
                }
            }
        }

        for cell in cells {
            let tableMD = "| H |\n| --- |\n| \(cell) |\n"
            guard case .table(_, _, _, let rows)? = MarkdownParser.parse(tableMD).first,
                  let parsedCell = rows.first?.first else {
                XCTFail("failed to parse table cell: \(cell)")
                continue
            }
            var proseTokens: [String] = []
            var skippedTokens: [String] = []
            collect(from: parsedCell.inlines, prose: &proseTokens, skipped: &skippedTokens)
            let ignored = SpellCheck.ignoredRanges(in: cell)
            let ns = cell as NSString

            for token in proseTokens {
                let range = ns.range(of: token)
                XCTAssertNotEqual(range.location, NSNotFound, "missing prose token \(token) in \(cell)")
                XCTAssertFalse(SpellCheck.intersects(range, anyOf: ignored),
                               "prose token '\(token)' parsed by MarkdownParser must not be ignored in: \(cell)")
            }
            for token in skippedTokens {
                let range = ns.range(of: token)
                XCTAssertNotEqual(range.location, NSNotFound, "missing skipped token \(token) in \(cell)")
                XCTAssertTrue(SpellCheck.intersects(range, anyOf: ignored),
                              "non-prose token '\(token)' parsed by MarkdownParser must be ignored in: \(cell)")
            }
        }
    }

    /// Item 1: hidden inline comments in Core — reading, escaping, non-entry lines, orphans, exact-byte edits, stripping.
    func testCommentsCore() {
        let example = """
        The build takes <!--c:7f3a-->about four minutes<!--/c:7f3a--> on a laptop.

        <!-- hashbrown:comments
        7f3a · you · 2026-12-09 · Is that with a cold cache?
        -->

        """
        let found = MarkdownComments.comments(in: example)
        XCTAssertEqual(found, [
            DocumentComment(
                id: "7f3a",
                words: "about four minutes",
                line: 1,
                entries: [CommentEntry(author: "you", date: "2026-12-09", text: "Is that with a cold cache?")]
            )
        ])

        // Escapes: line breaks, backslashes, `-->`, literal `--\>`, triple dash, ` · ` inside text.
        let tricky = "line1\nline2 \\ path --> arrow --\\> lit ---> triple -->--> two · middle · dots \\n end\\"
        let escaped = MarkdownComments.escapeText(tricky)
        XCTAssertFalse(escaped.contains("-->"), "escaped comment text must never contain -->: \(escaped)")
        XCTAssertFalse(escaped.contains("\n"), "escaped comment text must stay on one line: \(escaped)")
        XCTAssertEqual(MarkdownComments.unescapeText(escaped), tricky)

        // `--!>` ends an HTML comment too: GitHub showed the rest of such a note on the page (2026-12-13).
        let bang = "wow --!> still hidden --!-->"
        XCTAssertFalse(MarkdownComments.escapeText(bang).contains("--!>"))
        XCTAssertFalse(MarkdownComments.escapeText(bang).contains("-->"))
        XCTAssertEqual(MarkdownComments.unescapeText(MarkdownComments.escapeText(bang)), bang)
        XCTAssertFalse(MarkdownComments.formatEntryLine(id: "7f3a1b", author: "a --!> b", date: "2026-12-13", text: "x").contains("--!>"))

        // IDs: generated are 6 lowercase hex digits avoiding existing; agent IDs with letters, digits, - and _ are read.
        let generated = MarkdownComments.generateID(avoiding: ["000000", "7f3a1b"])
        XCTAssertEqual(generated.count, 6)
        XCTAssertTrue(generated.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) })
        XCTAssertFalse(["000000", "7f3a1b"].contains(generated))
        XCTAssertEqual(MarkdownComments.parseMarker("<!--c:agent_note-12-->")?.id, "agent_note-12")
        XCTAssertEqual(MarkdownComments.parseMarker("<!--/c:agent_note-12-->")?.closing, true)
        XCTAssertNil(MarkdownComments.parseMarker("<!-- c:bad -->"))
        XCTAssertNil(MarkdownComments.parseMarker("<!--c:-->"))

        // Non-entry lines kept, markers without lines and lines without markers left alone and reported.
        let mixed = """
        First <!--c:has_both-->alpha<!--/c:has_both--> and <!--c:marker-only-->beta<!--/c:marker-only-->.

        <!-- hashbrown:comments
        # freeform note kept as written
        has_both · alice · 2026-12-09 07:31 · Check this · please
        orphan_1 · claude · 2026-12-09 07:35 · Words were deleted
        -->

        """
        let mixedComments = MarkdownComments.comments(in: mixed)
        XCTAssertEqual(mixedComments, [
            DocumentComment(id: "has_both", words: "alpha", line: 1,
                            entries: [CommentEntry(author: "alice", date: "2026-12-09 07:31", text: "Check this · please")]),
            DocumentComment(id: "marker-only", words: "beta", line: 1, entries: []),
            DocumentComment(id: "orphan_1", words: nil, line: nil,
                            entries: [CommentEntry(author: "claude", date: "2026-12-09 07:35", text: "Words were deleted")])
        ])
        XCTAssertTrue(mixedComments[1].hasMarkers && !mixedComments[1].hasEntries)
        XCTAssertTrue(!mixedComments[2].hasMarkers && mixedComments[2].hasEntries)

        // Reply inserts after the thread's last entry and preserves non-entry lines and orphans byte for byte.
        var calendar = Calendar(identifier: .gregorian)
        let utc = TimeZone(secondsFromGMT: 0)!
        calendar.timeZone = utc
        let stamp = calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 7, minute: 40))!
        let replied = MarkdownComments.reply(in: mixed, id: "has_both", text: "Line one\nClose --> safe", author: "bob", date: stamp, timeZone: utc)
        let expectedReply = """
        First <!--c:has_both-->alpha<!--/c:has_both--> and <!--c:marker-only-->beta<!--/c:marker-only-->.

        <!-- hashbrown:comments
        # freeform note kept as written
        has_both · alice · 2026-12-09 07:31 · Check this · please
        has_both · bob · 2026-12-09 07:40 · Line one\\nClose --\\> safe
        orphan_1 · claude · 2026-12-09 07:35 · Words were deleted
        -->

        """
        XCTAssertEqual(replied, expectedReply)
        XCTAssertEqual(MarkdownComments.comments(in: expectedReply).first?.entries.last?.text, "Line one\nClose --> safe")
        XCTAssertNil(MarkdownComments.reply(in: mixed, id: "missing", text: "no", author: "bob", date: stamp, timeZone: utc))

        // Resolve removes only the target comment's markers and lines; non-entry line keeps the block alive.
        let resolvedOne = MarkdownComments.resolve(in: expectedReply, id: "has_both")
        let expectedAfterResolveOne = """
        First alpha and <!--c:marker-only-->beta<!--/c:marker-only-->.

        <!-- hashbrown:comments
        # freeform note kept as written
        orphan_1 · claude · 2026-12-09 07:35 · Words were deleted
        -->

        """
        XCTAssertEqual(resolvedOne, expectedAfterResolveOne)
        let resolvedOrphan = MarkdownComments.resolve(in: expectedAfterResolveOne, id: "orphan_1")
        XCTAssertEqual(resolvedOrphan, """
        First alpha and <!--c:marker-only-->beta<!--/c:marker-only-->.

        <!-- hashbrown:comments
        # freeform note kept as written
        -->

        """)
        XCTAssertNil(MarkdownComments.resolve(in: expectedAfterResolveOne, id: "unknown"))

        // Add then resolve round-trips byte for byte with LF, CRLF, and no trailing newline, leaving untouched blocks alone.
        for original in [
            "# Title\n\nKeep _underscore_.\n\nThe build takes about four minutes on a laptop.\n",
            "# Title\r\n\r\nThe build takes about four minutes on a laptop.\r\n",
            "The build takes about four minutes on a laptop."
        ] {
            let range = original.range(of: "about four minutes")!
            let added = MarkdownComments.add(in: original, range: range, text: "Cold cache?", author: "tester", date: stamp, timeZone: utc, id: "a1b2c3")
            XCTAssertEqual(added.id, "a1b2c3")
            XCTAssertTrue(added.text.contains("<!--c:a1b2c3-->about four minutes<!--/c:a1b2c3-->"))
            XCTAssertTrue(added.text.contains("a1b2c3 · tester · 2026-12-09 07:40 · Cold cache?"))
            if original.contains("_underscore_") {
                XCTAssertTrue(added.text.contains("Keep _underscore_."))
            }
            if original.contains("\r\n") {
                XCTAssertFalse(added.text.replacingOccurrences(of: "\r\n", with: "").contains("\n"), "CRLF preserved")
            }
            let back = MarkdownComments.resolve(in: added.text, id: "a1b2c3")
            XCTAssertEqual(back, original, "add then resolve must round-trip byte for byte")
            XCTAssertEqual(MarkdownComments.strippingComments(from: added.text), original, "stripping removes markers and block cleanly")
        }

        // Markers at the very start of a paragraph stay a paragraph (never MDBlock.html).
        let atStart = "<!--c:112233-->The **build**<!--/c:112233--> takes four minutes.\n\n<!-- hashbrown:comments\n112233 · tester · 2026-12-09 07:40 · First words\n-->\n"
        let parsedStart = MDDocument.parse(atStart)
        XCTAssertEqual(parsedStart.blocks.map(\.kindName), ["paragraph", "html"])
        XCTAssertEqual(MarkdownComments.comments(in: atStart).first?.words, "The build")

        // Markers and comment blocks inside fenced code blocks or inline code spans are ignored and never stripped.
        let withCode = """
        Use `<!--c:fake1-->code<!--/c:fake1-->` and <!--c:real1-->real<!--/c:real1-->.

        ```markdown
        <!--c:fake2-->example<!--/c:fake2-->

        <!-- hashbrown:comments
        fake2 · doc · 2026-12-09 · inside fence
        -->
        ```

        <!-- hashbrown:comments
        real1 · tester · 2026-12-09 07:40 · Real comment
        -->

        """
        XCTAssertEqual(MarkdownComments.comments(in: withCode).map(\.id), ["real1"])
        let strippedCode = MarkdownComments.strippingComments(from: withCode)
        XCTAssertTrue(strippedCode.contains("`<!--c:fake1-->code<!--/c:fake1-->`"))
        XCTAssertTrue(strippedCode.contains("<!--c:fake2-->example<!--/c:fake2-->"))
        XCTAssertTrue(strippedCode.contains("fake2 · doc · 2026-12-09 · inside fence"))
        XCTAssertFalse(strippedCode.contains("real1"))
        XCTAssertTrue(strippedCode.contains("and real."))

        // Nested and cross-formatting comments read plain words cleanly.
        let nested = "See <!--c:outer1-->takes **about <!--c:inner2-->four<!--/c:inner2--><!--/c:outer1--> minutes**.\n"
        let nestedComments = MarkdownComments.comments(in: nested)
        XCTAssertEqual(nestedComments.map(\.id), ["outer1", "inner2"])
        XCTAssertEqual(nestedComments.map(\.words), ["takes about four", "four"])

        // Review finding 4: comments block remains recognized, edited, resolved, and stripped even when text is appended after it.
        let withAppended = """
        The build takes <!--c:7f3a-->about four minutes<!--/c:7f3a--> on a laptop.

        <!-- hashbrown:comments
        7f3a · you · 2026-12-09 · Is that with a cold cache?
        -->

        ## Added later

        More text.

        """
        let midComments = MarkdownComments.comments(in: withAppended)
        XCTAssertEqual(midComments.count, 1)
        XCTAssertEqual(midComments.first?.entries.count, 1, "entries in a non-last comments block must still be read")
        let midDoc = MDDocument.parse(withAppended)
        XCTAssertNotNil(midDoc.commentsBlock, "MDDocument.commentsBlock must find a comments block before appended sections")
        XCTAssertFalse(midDoc.visibleBlocks.contains { if case .html(_, let s) = $0 { return MarkdownComments.isCommentsBlock(s) }; return false })
        let midAdded = MarkdownComments.add(in: withAppended, range: withAppended.range(of: "More text")!, text: "Second note", author: "tester", date: stamp, timeZone: utc, id: "bb2233")
        XCTAssertEqual(midAdded.text.components(separatedBy: "<!-- hashbrown:comments").count - 1, 1, "adding a comment must reuse the existing comments block, never create a second one")
        let midResolved = MarkdownComments.resolve(in: withAppended, id: "7f3a")
        XCTAssertEqual(midResolved, """
        The build takes about four minutes on a laptop.

        ## Added later

        More text.

        """, "resolving the last entry in a middle comments block keeps one blank line between surrounding blocks")
    }

    func testCommentWashReadsAtAA() {
        #if canImport(AppKit)
        var failures: [String] = []
        var visibilityFailures: [String] = []
        let lightRefWash = HBTheme.light.commentWash(emphasized: false)
        let lightRefBG = BarWash.lay(lightRefWash.withAlphaComponent(1), lightRefWash.alphaComponent, over: HBTheme.light.paper)
        let lightRefDelta = HBTheme.colorDistance(lightRefBG, HBTheme.light.paper)
        var restDeltaByKey: [String: CGFloat] = [:]

        for theme in HBTheme.all {
            let rest = theme.commentWash(emphasized: false)
            let emph = theme.commentWash(emphasized: true)
            if emph.alphaComponent <= rest.alphaComponent {
                failures.append("\(theme.id)(\(theme.isDark ? "dark" : "light")) emphasized alpha \(emph.alphaComponent) <= resting \(rest.alphaComponent)")
            }
            let restBG = BarWash.lay(rest.withAlphaComponent(1), rest.alphaComponent, over: theme.paper)
            let emphBG = BarWash.lay(emph.withAlphaComponent(1), emph.alphaComponent, over: theme.paper)
            for (label, bg) in [("rest", restBG), ("emph", emphBG)] {
                let inkRatio = HBTheme.contrast(theme.ink, bg)
                let linkRatio = HBTheme.contrast(theme.link, bg)
                if inkRatio < 4.5 {
                    failures.append("\(theme.id)(\(theme.isDark ? "dark" : "light")) \(label) ink=\(String(format: "%.2f", inkRatio))")
                }
                if linkRatio < 4.5 {
                    failures.append("\(theme.id)(\(theme.isDark ? "dark" : "light")) \(label) link=\(String(format: "%.2f", linkRatio))")
                }
            }
            // Perceptual separation against `paper` in CIELAB ΔE* (D65):
            // - Every light theme is at least as visible as the original Solar Dusk light baseline (ΔE* >= 6.0).
            // - Every dark theme is at least as visible as the light reference (ΔE* >= max(10.0, lightRefDelta))
            //   so dark washes stand out clearly at rest, and hovering/opening strengthens the wash noticeably.
            let restDelta = HBTheme.colorDistance(restBG, theme.paper)
            let emphDelta = HBTheme.colorDistance(emphBG, theme.paper)
            restDeltaByKey["\(theme.id)|\(theme.isDark ? "dark" : "light")"] = restDelta
            let minRest: CGFloat = theme.isDark ? max(10.0, lightRefDelta) : 6.0
            let minGain: CGFloat = theme.isDark ? 4.0 : 2.5
            if restDelta < minRest {
                visibilityFailures.append("\(theme.id)(\(theme.isDark ? "dark" : "light")) restΔE=\(String(format: "%.2f", restDelta)) < \(String(format: "%.2f", minRest))")
            }
            if emphDelta < restDelta + minGain {
                visibilityFailures.append("\(theme.id)(\(theme.isDark ? "dark" : "light")) emphΔE=\(String(format: "%.2f", emphDelta)) gain=\(String(format: "%.2f", emphDelta - restDelta)) < \(String(format: "%.2f", minGain))")
            }
        }
        // For every theme that has both a light and a dark look, the dark wash is at least as visible as its light pair.
        for theme in HBTheme.all where theme.isDark {
            if let lightDelta = restDeltaByKey["\(theme.id)|light"],
               let darkDelta = restDeltaByKey["\(theme.id)|dark"],
               darkDelta < lightDelta {
                visibilityFailures.append("\(theme.id) darkΔE=\(String(format: "%.2f", darkDelta)) < lightΔE=\(String(format: "%.2f", lightDelta))")
            }
        }
        XCTAssertTrue(failures.isEmpty, "comment wash fell below 4.5:1 AA:\n" + failures.prefix(12).joined(separator: "\n"))
        XCTAssertTrue(visibilityFailures.isEmpty, "comment wash too faint against paper (CIELAB ΔE*):\n" + visibilityFailures.prefix(12).joined(separator: "\n"))
        #endif
    }

    func testCommentsStrippedInPDFAndQuickLook() {
        #if canImport(AppKit)
        let withComments = """
        # Build Notes

        The build takes <!--c:7f3a1b-->about four minutes<!--/c:7f3a1b--> on a laptop.

        ![<!--c:aa1122-->Build chart<!--/c:aa1122-->](missing.png)

        <!-- hashbrown:comments
        7f3a1b · tester · 2026-12-09 07:31 · Is that with a cold cache?
        aa1122 · tester · 2026-12-09 07:32 · Update chart
        -->

        """
        let clean = MarkdownComments.strippingComments(from: withComments)

        // PDF export path
        let pdf = PDFExporter.document(text: withComments, filename: "notes.md")
        let pdfText = pdf.string ?? ""
        XCTAssertTrue(pdfText.contains("about four minutes"), "PDF keeps visible commented words: \(pdfText)")
        XCTAssertFalse(pdfText.contains("<!--"), "PDF must not carry comment markers: \(pdfText)")
        XCTAssertFalse(pdfText.contains("7f3a1b"), "PDF must not carry comment IDs: \(pdfText)")
        XCTAssertFalse(pdfText.contains("aa1122"), "PDF must not carry comment IDs inside alt text: \(pdfText)")
        XCTAssertFalse(pdfText.contains("cold cache"), "PDF must not carry comment entries: \(pdfText)")
        XCTAssertFalse(pdfText.contains("hashbrown:comments"), "PDF must not carry comments block: \(pdfText)")

        // Quick Look path
        let prepared = FilePrep.prepare(data: Data(withComments.utf8), filename: "notes.md")
        let qlPDF = PDFExporter.document(prepared: prepared, baseURL: nil, theme: .paper, quickLook: true)
        let qlText = qlPDF.string ?? ""
        XCTAssertTrue(qlText.contains("about four minutes"), "Quick Look keeps visible commented words: \(qlText)")
        XCTAssertFalse(qlText.contains("<!--"), "Quick Look must not carry comment markers: \(qlText)")
        XCTAssertFalse(qlText.contains("aa1122"), "Quick Look must not carry comment IDs: \(qlText)")
        XCTAssertFalse(qlText.contains("cold cache"), "Quick Look must not carry comment entries: \(qlText)")

        // Direct renderMarkdown on parsed document must also match clean output (no trailing block).
        let directPDF = PDFExporter.renderMarkdown(MDDocument.parse(withComments), theme: .paper, baseURL: nil)
        let cleanPDF = PDFExporter.document(text: clean, filename: "notes.md")
        XCTAssertEqual(directPDF.pageCount, cleanPDF.pageCount)
        XCTAssertFalse((directPDF.string ?? "").contains("cold cache"))
        XCTAssertFalse((directPDF.string ?? "").contains("<!--"))
        #endif
    }

    func testCommentsCLI() throws {
        let cliURL = Bundle(for: CoreTests.self).bundleURL
            .deletingLastPathComponent()
            .appendingPathComponent("hashbrown")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: cliURL.path), "built CLI binary at \(cliURL.path)")

        func runCLI(_ args: [String]) -> (status: Int32, stdout: String, stderr: String) {
            let p = Process()
            p.executableURL = cliURL
            p.arguments = args
            let outPipe = Pipe()
            let errPipe = Pipe()
            p.standardOutput = outPipe
            p.standardError = errPipe
            p.standardInput = FileHandle.nullDevice
            try? p.run()
            let out = outPipe.fileHandleForReading.readDataToEndOfFile()
            let err = errPipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return (p.terminationStatus, String(decoding: out, as: UTF8.self), String(decoding: err, as: UTF8.self))
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hb-cli-comments-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("notes.md")

        let initial = """
        # Build Notes

        Keep _underscore_ untouched.

        The build takes <!--c:7f3a1b-->about four minutes<!--/c:7f3a1b--> and <!--c:mk0001-->one step<!--/c:mk0001-->.

        <!-- hashbrown:comments
        # keep this non-entry line
        7f3a1b · alice · 2026-12-09 07:31 · Is that with a cold cache?
        orph01 · bob · 2026-12-09 07:32 · Words are gone
        -->

        """
        try initial.write(to: file, atomically: true, encoding: .utf8)

        // 1. Plain list: ID, words, line, entries, markers-without-lines, lines-without-markers.
        let list = runCLI(["comments", file.path])
        XCTAssertEqual(list.status, 0, "stderr: \(list.stderr)")
        XCTAssertTrue(list.stdout.contains("7f3a1b"), list.stdout)
        XCTAssertTrue(list.stdout.contains("line 5"), list.stdout)
        XCTAssertTrue(list.stdout.contains("about four minutes"), list.stdout)
        XCTAssertTrue(list.stdout.contains("alice · 2026-12-09 07:31 · Is that with a cold cache?"), list.stdout)
        XCTAssertTrue(list.stdout.contains("mk0001") && list.stdout.contains("markers without lines"), list.stdout)
        XCTAssertTrue(list.stdout.contains("orph01") && list.stdout.contains("lines without markers"), list.stdout)

        // 2. JSON list.
        let jsonList = runCLI(["comments", file.path, "--json"])
        XCTAssertEqual(jsonList.status, 0, "stderr: \(jsonList.stderr)")
        let parsed = try JSONSerialization.jsonObject(with: Data(jsonList.stdout.utf8)) as? [[String: Any]]
        XCTAssertEqual(parsed?.count, 3, jsonList.stdout)
        XCTAssertEqual(parsed?[0]["id"] as? String, "7f3a1b")
        XCTAssertEqual(parsed?[0]["words"] as? String, "about four minutes")
        XCTAssertEqual(parsed?[0]["line"] as? Int, 5)
        XCTAssertEqual(parsed?[0]["status"] as? String, "open")
        XCTAssertEqual((parsed?[0]["entries"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual(parsed?[1]["id"] as? String, "mk0001")
        XCTAssertEqual(parsed?[1]["status"] as? String, "markers-without-lines")
        XCTAssertEqual(parsed?[2]["id"] as? String, "orph01")
        XCTAssertEqual(parsed?[2]["status"] as? String, "lines-without-markers")
        XCTAssertNil(parsed?[2]["line"])

        // 3. --reply appends entry with --by author, preserves untouched blocks and non-entry lines byte-for-byte.
        let reply = runCLI(["comments", file.path, "--reply", "7f3a1b", "Yes, cold cache.\nSecond line", "--by", "claude"])
        XCTAssertEqual(reply.status, 0, "stderr: \(reply.stderr)")
        let afterReply = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(afterReply.contains("Keep _underscore_ untouched.\n"), afterReply)
        XCTAssertTrue(afterReply.contains("# keep this non-entry line\n"), afterReply)
        XCTAssertTrue(afterReply.contains("7f3a1b · alice · 2026-12-09 07:31 · Is that with a cold cache?\n7f3a1b · claude · "), afterReply)
        XCTAssertTrue(afterReply.contains(" · Yes, cold cache.\\nSecond line\n"), afterReply)

        // 4. --reply with unknown ID exits 1 and leaves bytes untouched.
        let badReply = runCLI(["comments", file.path, "--reply", "zzzz99", "Nope", "--by", "claude"])
        XCTAssertEqual(badReply.status, 1)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), afterReply)

        // 5. --resolve removes markers and entries for ID, keeps other comments and non-entry lines untouched.
        let resolve = runCLI(["comments", file.path, "--resolve", "7f3a1b"])
        XCTAssertEqual(resolve.status, 0, "stderr: \(resolve.stderr)")
        let afterResolve = try String(contentsOf: file, encoding: .utf8)
        let expectedAfterResolve = """
        # Build Notes

        Keep _underscore_ untouched.

        The build takes about four minutes and <!--c:mk0001-->one step<!--/c:mk0001-->.

        <!-- hashbrown:comments
        # keep this non-entry line
        orph01 · bob · 2026-12-09 07:32 · Words are gone
        -->

        """
        XCTAssertEqual(afterResolve, expectedAfterResolve)

        // 6. --resolve on unknown ID exits 1; misuse (both --reply and --resolve) exits 2.
        let badResolve = runCLI(["comments", file.path, "--resolve", "7f3a1b"])
        XCTAssertEqual(badResolve.status, 1)
        let misuse = runCLI(["comments", file.path, "--reply", "orph01", "hi", "--resolve", "orph01"])
        XCTAssertEqual(misuse.status, 2)

        // 7. Empty comments file lists cleanly and exits 0.
        let emptyFile = dir.appendingPathComponent("empty.md")
        try "Plain text.\n".write(to: emptyFile, atomically: true, encoding: .utf8)
        let emptyList = runCLI(["comments", emptyFile.path, "--json"])
        XCTAssertEqual(emptyList.status, 0)
        XCTAssertEqual(emptyList.stdout.trimmingCharacters(in: .whitespacesAndNewlines), "[\n\n]")

        // 8. Review finding 7: --reply and --resolve on a symlink update the real file and preserve the symlink.
        let realFile = dir.appendingPathComponent("real.md")
        let linkFile = dir.appendingPathComponent("link.md")
        try """
        Hello <!--c:aa11bb-->world<!--/c:aa11bb-->.

        <!-- hashbrown:comments
        aa11bb · alice · 2026-12-09 07:31 · Check this
        -->

        """.write(to: realFile, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: linkFile, withDestinationURL: realFile)
        let symReply = runCLI(["comments", linkFile.path, "--reply", "aa11bb", "Checked", "--by", "claude"])
        XCTAssertEqual(symReply.status, 0, "stderr: \(symReply.stderr)")
        let linkAttrsAfterReply = try FileManager.default.attributesOfItem(atPath: linkFile.path)
        XCTAssertEqual(linkAttrsAfterReply[.type] as? FileAttributeType, .typeSymbolicLink, "symlink must remain a symlink after --reply")
        XCTAssertTrue((try String(contentsOf: realFile, encoding: .utf8)).contains("aa11bb · claude · "), "real target file must receive the reply")
        let symResolve = runCLI(["comments", linkFile.path, "--resolve", "aa11bb"])
        XCTAssertEqual(symResolve.status, 0, "stderr: \(symResolve.stderr)")
        let linkAttrsAfterResolve = try FileManager.default.attributesOfItem(atPath: linkFile.path)
        XCTAssertEqual(linkAttrsAfterResolve[.type] as? FileAttributeType, .typeSymbolicLink, "symlink must remain a symlink after --resolve")
        XCTAssertEqual(try String(contentsOf: realFile, encoding: .utf8), "Hello world.\n")

        // 9. A byte-order mark, the file's permissions and its extended attributes (Finder tags are one) are kept.
        let kept = dir.appendingPathComponent("kept.md")
        let mark = Data([0xEF, 0xBB, 0xBF])
        try (mark + Data("Hello <!--c:aa11bb-->world<!--/c:aa11bb-->.\r\n".utf8)).write(to: kept)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: kept.path)
        XCTAssertEqual(setxattr(kept.path, "com.example.tag", "red", 3, 0, 0), 0)
        for change in [["--reply", "aa11bb", "Checked"], ["--resolve", "aa11bb"]] {
            let result = runCLI(["comments", kept.path] + change)
            XCTAssertEqual(result.status, 0, "stderr: \(result.stderr)")
            XCTAssertEqual(try Data(contentsOf: kept).prefix(3), mark, "\(change[0]) keeps the byte-order mark")
            XCTAssertEqual(getxattr(kept.path, "com.example.tag", nil, 0, 0, 0), 3, "\(change[0]) keeps extended attributes")
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: kept.path)[.posixPermissions] as? Int, 0o600)
        }
        XCTAssertEqual(try Data(contentsOf: kept), mark + Data("Hello world.\r\n".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), ["empty.md", "kept.md", "link.md", "notes.md", "real.md"], "nothing is left beside the file")
    }

    /// Item 9: line-start opening markers get a `<span></span>` shield so GitHub renders the paragraph/list/quote
    /// cleanly; the pair is treated as one marker for reading, stats, PDF/Quick Look, CLI, strip, and resolve,
    /// while bare hand-written markers and unrelated user `<span></span>` tags stay supported/untouched.
    func testCommentsLineStartShield() throws {
        var calendar = Calendar(identifier: .gregorian)
        let utc = TimeZone(secondsFromGMT: 0)!
        calendar.timeZone = utc
        let stamp = calendar.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 9, minute: 30))!

        // 1. Four core line-start places: paragraph start, wrapped line start, list item, quote.
        let paraSrc = "**The build** takes about *four* minutes\non a laptop.\n"
        let paraAdded = MarkdownComments.add(in: paraSrc, range: paraSrc.range(of: "**The build** takes")!, text: "Cold cache?", author: "tester", date: stamp, timeZone: utc, id: "7f3a1b")
        XCTAssertEqual(paraAdded.text, """
        <span></span><!--c:7f3a1b-->**The build** takes<!--/c:7f3a1b--> about *four* minutes
        on a laptop.

        <!-- hashbrown:comments
        7f3a1b · tester · 2026-12-09 09:30 · Cold cache?
        -->

        """)

        let wrapSrc = "A wrapped paragraph that goes on\nand **here** the comment starts a line.\n"
        let wrapAdded = MarkdownComments.add(in: wrapSrc, range: wrapSrc.range(of: "and **here** the comment")!, text: "Wrapped line", author: "tester", date: stamp, timeZone: utc, id: "bb2233")
        XCTAssertEqual(wrapAdded.text, """
        A wrapped paragraph that goes on
        <span></span><!--c:bb2233-->and **here** the comment<!--/c:bb2233--> starts a line.

        <!-- hashbrown:comments
        bb2233 · tester · 2026-12-09 09:30 · Wrapped line
        -->

        """)

        let listSrc = "- **Item** one of a list\n- Item two\n"
        let listAdded = MarkdownComments.add(in: listSrc, range: listSrc.range(of: "**Item** one")!, text: "First item", author: "tester", date: stamp, timeZone: utc, id: "cc3344")
        XCTAssertEqual(listAdded.text, """
        - <span></span><!--c:cc3344-->**Item** one<!--/c:cc3344--> of a list
        - Item two

        <!-- hashbrown:comments
        cc3344 · tester · 2026-12-09 09:30 · First item
        -->

        """)

        let quoteSrc = "> **Quoted** words in a quote\n"
        let quoteAdded = MarkdownComments.add(in: quoteSrc, range: quoteSrc.range(of: "**Quoted** words")!, text: "Check quote", author: "tester", date: stamp, timeZone: utc, id: "dd4455")
        XCTAssertEqual(quoteAdded.text, """
        > <span></span><!--c:dd4455-->**Quoted** words<!--/c:dd4455--> in a quote

        <!-- hashbrown:comments
        dd4455 · tester · 2026-12-09 09:30 · Check quote
        -->

        """)

        // Additional line-start containers that GitHub treats as HTML blocks without a shield:
        // ordered list, nested quote, quoted list, indented continuation, setext heading.
        let orderedSrc = "1. **First** ordered item\n"
        let orderedAdded = MarkdownComments.add(in: orderedSrc, range: orderedSrc.range(of: "**First**")!, text: "Ordered", author: "tester", date: stamp, timeZone: utc, id: "110011")
        XCTAssertTrue(orderedAdded.text.hasPrefix("1. <span></span><!--c:110011-->**First**<!--/c:110011--> ordered item\n"), orderedAdded.text)

        let deepQuoteSrc = "> > **Deep** quote\n"
        let deepQuoteAdded = MarkdownComments.add(in: deepQuoteSrc, range: deepQuoteSrc.range(of: "**Deep**")!, text: "Deep", author: "tester", date: stamp, timeZone: utc, id: "110022")
        XCTAssertTrue(deepQuoteAdded.text.hasPrefix("> > <span></span><!--c:110022-->**Deep**<!--/c:110022--> quote\n"), deepQuoteAdded.text)

        let quotedListSrc = "> - **Quoted** list\n"
        let quotedListAdded = MarkdownComments.add(in: quotedListSrc, range: quotedListSrc.range(of: "**Quoted**")!, text: "QL", author: "tester", date: stamp, timeZone: utc, id: "110033")
        XCTAssertTrue(quotedListAdded.text.hasPrefix("> - <span></span><!--c:110033-->**Quoted**<!--/c:110033--> list\n"), quotedListAdded.text)

        let setextSrc = "**Setext** Title\n================\n"
        let setextAdded = MarkdownComments.add(in: setextSrc, range: setextSrc.range(of: "**Setext**")!, text: "Setext", author: "tester", date: stamp, timeZone: utc, id: "110044")
        XCTAssertTrue(setextAdded.text.hasPrefix("<span></span><!--c:110044-->**Setext**<!--/c:110044--> Title\n================\n"), setextAdded.text)

        // Places that do NOT need a shield: ATX heading, mid-line, task list item.
        let headingSrc = "# **Heading** words here\n"
        let headingAdded = MarkdownComments.add(in: headingSrc, range: headingSrc.range(of: "**Heading**")!, text: "Heading", author: "tester", date: stamp, timeZone: utc, id: "ee5566")
        XCTAssertTrue(headingAdded.text.hasPrefix("# <!--c:ee5566-->**Heading**<!--/c:ee5566--> words here\n"), headingAdded.text)

        let taskSrc = "- [ ] **Open** task\n"
        let taskAdded = MarkdownComments.add(in: taskSrc, range: taskSrc.range(of: "**Open**")!, text: "Task", author: "tester", date: stamp, timeZone: utc, id: "ee5577")
        XCTAssertTrue(taskAdded.text.hasPrefix("- [ ] <!--c:ee5577-->**Open**<!--/c:ee5577--> task\n"), taskAdded.text)

        // 2. Leading and trailing whitespace (including newlines) trimmed from the commented range so a closing
        //    marker never starts a line and a trimmed leading newline still triggers the line-start shield.
        let trimWrap = MarkdownComments.add(in: wrapSrc, range: wrapSrc.range(of: "\nand **here** ")!, text: "Trimmed", author: "tester", date: stamp, timeZone: utc, id: "ff6677")
        XCTAssertTrue(trimWrap.text.contains("goes on\n<span></span><!--c:ff6677-->and **here**<!--/c:ff6677--> the"), trimWrap.text)
        let trimTrailingNL = MarkdownComments.add(in: wrapSrc, range: wrapSrc.range(of: "goes on\n")!, text: "No close at line start", author: "tester", date: stamp, timeZone: utc, id: "ff6688")
        XCTAssertTrue(trimTrailingNL.text.contains("that <!--c:ff6688-->goes on<!--/c:ff6688-->\nand **here**"), trimTrailingNL.text)

        // 3. Round trip: parsing keeps paragraph/list/quote (never MDBlock.html), serializer round-trips byte-for-byte,
        //    comments(in:) reads exact words & lines, word count ignores markers, Resolve & Strip remove `<span></span>` too.
        let cases: [(name: String, original: String, added: String, id: String, words: String, line: Int, kind: String)] = [
            ("paragraph", paraSrc, paraAdded.text, "7f3a1b", "The build takes", 1, "paragraph"),
            ("wrapped", wrapSrc, wrapAdded.text, "bb2233", "and here the comment", 2, "paragraph"),
            ("list", listSrc, listAdded.text, "cc3344", "Item one", 1, "list"),
            ("quote", quoteSrc, quoteAdded.text, "dd4455", "Quoted words", 1, "quote"),
        ]
        for tc in cases {
            let doc = MDDocument.parse(tc.added)
            XCTAssertEqual(doc.visibleBlocks.map(\.kindName), [tc.kind], "\(tc.name) must parse as \(tc.kind), not html")
            XCTAssertEqual(MarkdownSerializer.serializeDocument(doc), tc.added, "\(tc.name) must round-trip byte for byte")
            let read = MarkdownComments.comments(in: tc.added)
            XCTAssertEqual(read.count, 1, tc.name)
            XCTAssertEqual(read.first?.id, tc.id, tc.name)
            XCTAssertEqual(read.first?.words, tc.words, tc.name)
            XCTAssertEqual(read.first?.line, tc.line, tc.name)
            XCTAssertEqual(DocumentStats.count(document: doc), DocumentStats.count(document: MDDocument.parse(tc.original)), "\(tc.name) stats must ignore shielded marker")
            XCTAssertEqual(MarkdownComments.resolve(in: tc.added, id: tc.id), tc.original, "\(tc.name) resolve must remove <span></span> with markers")
            XCTAssertEqual(MarkdownComments.strippingComments(from: tc.added), tc.original, "\(tc.name) strip must remove <span></span> with markers")
            #if canImport(AppKit)
            let pdfText = PDFExporter.document(text: tc.added, filename: "notes.md").string ?? ""
            XCTAssertFalse(pdfText.contains("span") || pdfText.contains("<!--") || pdfText.contains(tc.id), "\(tc.name) PDF must omit shielded marker: \(pdfText)")
            let qlPrepared = FilePrep.prepare(data: Data(tc.added.utf8), filename: "notes.md")
            let qlText = PDFExporter.document(prepared: qlPrepared, baseURL: nil, theme: .paper, quickLook: true).string ?? ""
            XCTAssertFalse(qlText.contains("span") || qlText.contains("<!--") || qlText.contains(tc.id), "\(tc.name) Quick Look must omit shielded marker: \(qlText)")
            #endif
        }

        // 4. Bare marker at a line's start WITHOUT `<span></span>` (hand-written or morning's build) is still read & resolved.
        let bareAtStart = """
        <!--c:old001-->**The build** takes<!--/c:old001--> about four minutes.

        - <!--c:old002-->**Item** one<!--/c:old002--> of a list

        > <!--c:old003-->**Quoted** words<!--/c:old003--> in a quote

        <!-- hashbrown:comments
        old001 · tester · 2026-12-09 · Bare para
        old002 · tester · 2026-12-09 · Bare list
        old003 · tester · 2026-12-09 · Bare quote
        -->

        """
        let bareDoc = MDDocument.parse(bareAtStart)
        XCTAssertEqual(bareDoc.visibleBlocks.map(\.kindName), ["paragraph", "list", "quote"])
        let bareComments = MarkdownComments.comments(in: bareAtStart)
        XCTAssertEqual(bareComments.map(\.id), ["old001", "old002", "old003"])
        XCTAssertEqual(bareComments.map(\.words), ["The build takes", "Item one", "Quoted words"])
        XCTAssertEqual(MarkdownComments.resolve(in: bareAtStart, id: "old001")?.contains("<!--c:old001-->"), false)

        // 5. User's own `<span></span>` elsewhere in the file is left completely untouched.
        let userSpan = "Keep <span></span> here and <span></span><!-- ordinary comment --> too.\n\n**First** line.\n"
        let withUserSpan = MarkdownComments.add(in: userSpan, range: userSpan.range(of: "**First**")!, text: "Note", author: "tester", date: stamp, timeZone: utc, id: "aa9900").text
        XCTAssertTrue(withUserSpan.contains("Keep <span></span> here and <span></span><!-- ordinary comment --> too.\n\n<span></span><!--c:aa9900-->**First**<!--/c:aa9900--> line.\n"), withUserSpan)
        XCTAssertEqual(MarkdownComments.resolve(in: withUserSpan, id: "aa9900"), userSpan)
        XCTAssertEqual(MarkdownComments.strippingComments(from: withUserSpan), userSpan)

        // 6. Nested comments at line start: resolving the outer one keeps `<span></span>` shielding the inner one;
        //    resolving the inner one then removes `<span></span>` cleanly.
        let nestedStart = """
        <span></span><!--c:aaaa11--><!--c:bbbb22-->**Double**<!--/c:bbbb22--><!--/c:aaaa11--> start.

        <!-- hashbrown:comments
        aaaa11 · tester · 2026-12-09 · Outer
        bbbb22 · tester · 2026-12-09 · Inner
        -->

        """
        let afterOuter = MarkdownComments.resolve(in: nestedStart, id: "aaaa11")
        XCTAssertEqual(afterOuter, """
        <span></span><!--c:bbbb22-->**Double**<!--/c:bbbb22--> start.

        <!-- hashbrown:comments
        bbbb22 · tester · 2026-12-09 · Inner
        -->

        """)
        XCTAssertEqual(MarkdownComments.resolve(in: afterOuter ?? "", id: "bbbb22"), "**Double** start.\n")

        // 6b. Nested comments where both start a line and each carries its own `<span></span>` (e.g. triple-click
        //     on an already-commented paragraph): resolving the outer one must not leave `<span></span><span></span>`.
        let nestedBothShielded = """
        <span></span><!--c:bb0002--><span></span><!--c:aa0001-->**The build**<!--/c:aa0001--> takes about four minutes.<!--/c:bb0002-->

        <!-- hashbrown:comments
        aa0001 · tester · 2026-12-09 · Inner
        bb0002 · tester · 2026-12-09 · Outer
        -->

        """
        let afterOuterBoth = MarkdownComments.resolve(in: nestedBothShielded, id: "bb0002")
        XCTAssertEqual(afterOuterBoth, """
        <span></span><!--c:aa0001-->**The build**<!--/c:aa0001--> takes about four minutes.

        <!-- hashbrown:comments
        aa0001 · tester · 2026-12-09 · Inner
        -->

        """)
        XCTAssertEqual(MDDocument.parse(afterOuterBoth ?? "").visibleBlocks.map(\.kindName), ["paragraph"])
        XCTAssertEqual(MarkdownComments.comments(in: afterOuterBoth ?? "").first?.words, "The build")
        XCTAssertEqual(MarkdownComments.resolve(in: afterOuterBoth ?? "", id: "aa0001"), "**The build** takes about four minutes.\n")

        let afterInnerBoth = MarkdownComments.resolve(in: nestedBothShielded, id: "aa0001")
        XCTAssertEqual(afterInnerBoth, """
        <span></span><!--c:bb0002-->**The build** takes about four minutes.<!--/c:bb0002-->

        <!-- hashbrown:comments
        bb0002 · tester · 2026-12-09 · Outer
        -->

        """)
        XCTAssertEqual(MarkdownComments.resolve(in: afterInnerBoth ?? "", id: "bb0002"), "**The build** takes about four minutes.\n")

        // 6c. Closing marker at line start (e.g. after editing a wrapped line or splitting a paragraph): serializer
        //     shields it with `<span></span>`, parser keeps it out of HTML blocks, and Resolve/strip remove it cleanly.
        let wrappedCloseBlock = MDBlock.paragraph(id: UUID(), inlines: [
            .text("wrapped at "), .html("<!--c:a1-->"), .text("odd"), .softBreak,
            .html("<!--/c:a1-->"), .text(" with "), .strong([.text("bold")]), .text(" text.")
        ])
        let serializedWrappedClose = MarkdownSerializer.serialize([wrappedCloseBlock])
        XCTAssertEqual(serializedWrappedClose, "wrapped at <!--c:a1-->odd\n<span></span><!--/c:a1--> with **bold** text.")

        let paraStartCloseBlock = MDBlock.paragraph(id: UUID(), inlines: [
            .html("<!--/c:a1-->"), .text(" on a "), .strong([.text("laptop")]), .text(" today.")
        ])
        let serializedParaClose = MarkdownSerializer.serialize([paraStartCloseBlock])
        XCTAssertEqual(serializedParaClose, "<span></span><!--/c:a1--> on a **laptop** today.")

        let shieldedCloseDoc = """
        wrapped at <!--c:a1-->odd
        <span></span><!--/c:a1--> with **bold** text.

        <!-- hashbrown:comments
        a1 · tester · 2026-12-09 · Wrapped close
        -->

        """
        let parsedCloseDoc = MDDocument.parse(shieldedCloseDoc)
        XCTAssertEqual(parsedCloseDoc.visibleBlocks.map(\.kindName), ["paragraph"])
        let parsedCloseComments = MarkdownComments.comments(in: shieldedCloseDoc)
        XCTAssertEqual(parsedCloseComments.count, 1)
        XCTAssertEqual(parsedCloseComments[0].words, "odd\n")
        XCTAssertEqual(MarkdownComments.resolve(in: shieldedCloseDoc, id: "a1"), "wrapped at odd\n with **bold** text.\n")
        XCTAssertEqual(MarkdownComments.strippingComments(from: shieldedCloseDoc), "wrapped at odd\n with **bold** text.\n")

        let splitCloseDoc = """
        <span></span><!--c:a1-->The build takes about four

        <span></span><!--/c:a1--> on a **laptop** today.

        <!-- hashbrown:comments
        a1 · tester · 2026-12-09 · Split close
        -->

        """
        XCTAssertEqual(MDDocument.parse(splitCloseDoc).visibleBlocks.map(\.kindName), ["paragraph", "paragraph"])
        XCTAssertEqual(MarkdownComments.resolve(in: splitCloseDoc, id: "a1"), "The build takes about four\n\n on a **laptop** today.\n")
        XCTAssertEqual(MarkdownComments.strippingComments(from: splitCloseDoc), "The build takes about four\n\n on a **laptop** today.\n")

        // 6d. Footnote definition opening words get `<span></span>` so GitHub does not render the footnote raw.
        let footnoteSrc = "Text[^1].\n\n[^1]: Footnote **text** here and more.\n"
        let footnoteAdded = MarkdownComments.add(
            in: footnoteSrc,
            range: footnoteSrc.range(of: "Footnote **text** here")!,
            text: "Footnote note",
            author: "tester",
            date: stamp,
            timeZone: utc,
            id: "f1f1f1"
        )
        XCTAssertEqual(footnoteAdded.text, """
        Text[^1].

        [^1]: <span></span><!--c:f1f1f1-->Footnote **text** here<!--/c:f1f1f1--> and more.

        <!-- hashbrown:comments
        f1f1f1 · tester · 2026-12-09 09:30 · Footnote note
        -->

        """)
        XCTAssertEqual(MarkdownComments.comments(in: footnoteAdded.text).first?.words, "Footnote text here")
        XCTAssertEqual(MarkdownComments.resolve(in: footnoteAdded.text, id: "f1f1f1"), footnoteSrc)

        // 7. CLI `hashbrown comments --resolve` removes `<span></span>` together with the markers.
        let cliURL = Bundle(for: CoreTests.self).bundleURL
            .deletingLastPathComponent()
            .appendingPathComponent("hashbrown")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hb-cli-shield-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("shield.md")
        try paraAdded.text.write(to: file, atomically: true, encoding: .utf8)
        let proc = Process()
        proc.executableURL = cliURL
        proc.arguments = ["comments", file.path, "--resolve", "7f3a1b"]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), paraSrc)
    }
}
