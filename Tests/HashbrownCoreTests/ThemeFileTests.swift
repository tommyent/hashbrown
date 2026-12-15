#if canImport(AppKit)
import AppKit
import XCTest
@testable import HashbrownCore

final class ThemeFileTests: XCTestCase {
    func testDownloadMatchesGuideAndLoadsBothLooks() throws {
        let docs = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("docs")
        let data = try Data(contentsOf: docs.appendingPathComponent("Harbor.json"))
        let sample = try ThemeFile(data: data)
        XCTAssertEqual(sample.id, "custom.harbor")
        XCTAssertEqual(sample.name, "Harbor")
        XCTAssertFalse(try XCTUnwrap(sample.light).isDark)
        XCTAssertTrue(try XCTUnwrap(sample.dark).isDark)
        let guide = try String(contentsOf: docs.appendingPathComponent("themes.html"), encoding: .utf8)
        let offline = try String(contentsOf: docs.appendingPathComponent("themes.md"), encoding: .utf8)
        XCTAssertTrue(offline.contains(String(decoding: data, as: UTF8.self)))
        XCTAssertEqual(try ThemeFile(url: docs.appendingPathComponent("Harbor.json")).id, sample.id)
        let plain = guide.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        XCTAssertTrue(plain.contains(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)))
    }

    func testOneLookFallsBackAndLiftsLowContrastInk() throws {
        let sample = try ThemeFile(data: Data(#"{"id":"Dawn-2","name":" Dawn ","light":{"paper":"FFFFFF","ink":"EEEEEE","accent":"FFEEDD"}}"#.utf8))
        XCTAssertEqual(sample.id, "custom.dawn-2")
        XCTAssertEqual(sample.name, "Dawn")
        XCTAssertNil(sample.dark)
        let theme = sample.look(dark: true)
        XCTAssertFalse(theme.isDark)
        XCTAssertEqual(theme.codeBackground, theme.paper)
        XCTAssertGreaterThanOrEqual(HBTheme.contrast(theme.ink, theme.paper), 4.5)
    }

    func testRejectsBrokenOrUnreadableThemes() {
        let valid = ##"{"id":"test","name":"Test","dark":{"paper":"#111111","ink":"ffffff","accent":"abcdef"}}"##
        for (from, to) in [("test", "../file"), ("Test", " "), ("paper", "background"), ("#111111", "#ffffff"),
                           ("abcdef", "#xyz"), ("dark", "day"), ("accent", "accentInk"),
                           ("Test", String(repeating: "X", count: 49)), ("test", String(repeating: "a", count: 65))] {
            XCTAssertThrowsError(try ThemeFile(data: Data(valid.replacingOccurrences(of: from, with: to).utf8)))
        }
        XCTAssertThrowsError(try ThemeFile(data: Data(#"{"id":"test","name":"Test"}"#.utf8)))
        XCTAssertThrowsError(try ThemeFile(data: Data((valid + String(repeating: " ", count: ThemeFile.byteLimit)).utf8)))
    }
}
#endif
