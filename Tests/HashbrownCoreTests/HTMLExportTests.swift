#if canImport(AppKit)
import XCTest
@testable import HashbrownCore

final class HTMLExportTests: XCTestCase {
    func testPageKeepsWorkingLinksAndStructure() throws {
        let source = """
        # Road & rail

        - [Notes](#notes-1)

        ## Notes

        | Stop | Distance |
        | --- | ---: |
        | Pier | 1 km |

        ## Notes

        See [the route][map] and **take a coat**.

        [map]: https://example.org/map

        - [x] Water
        - [ ] Lunch
        """
        let page = try HTMLExporter.page(markdown: source, title: "A < B", beside: nil)
        for part in ["<title>A &lt; B</title>", "Road &amp; rail", "href=\"#notes-1\"",
                     "id=\"notes-1\"", "<table>", "1 km", "<strong>take a coat</strong>",
                     "https://example.org/map", "☑", "☐"] {
            XCTAssertTrue(page.contains(part), part)
        }
    }

    func testExportLeavesOutActiveMarkupAndLocalPaths() throws {
        let input = """
        [Read](javascript:bad) ![Beach](https://example.org/sea.png)

        ![Outside](/private/other.png)

        <p onclick="bad()"><b>Keep these words</b><script>hidden()</script></p>

        <details>
        <summary>Look inside</summary>

        **More**

        </details>
        """
        let page = try HTMLExporter.page(markdown: input, title: "Notes", beside: nil)
        for unsafe in ["javascript:", "<script", "onclick=", "hidden()", "src=\"https:", "/private/other.png"] {
            XCTAssertFalse(page.contains(unsafe), unsafe)
        }
        for part in ["Keep these words", "<details", "<summary>Look inside</summary>", "More",
                     "href=\"https://example.org/sea.png\"", "Outside", "default-src 'none'"] {
            XCTAssertTrue(page.contains(part), part)
        }
    }
}
#endif
