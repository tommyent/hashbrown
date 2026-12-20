#if APP_CHECKS
import AppKit
import SwiftUI

extension AppChecks {
    /// Change Font for This File: the page's text, and what its tables, callouts and HTML show, in the file's own
    /// font through edits, a theme change and a reopen; headings and code with a font of their own keep it; another
    /// page, the setting and the Markdown stay as they were; Use Global Font takes it back.
    static func checkFileFont() {
        let app = AppState.shared
        let old = app.typography
        defer { app.typography = old }
        var style = Typography()
        style.text = "Georgia"
        style.mono = "Menlo"
        style.headings[1].family = "Helvetica"
        app.typography = style

        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("hashbrown-file-font-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let source = "# Top\n\n## Part\n\nWords **bold** and *italic* with `code`.\n\n- item\n\n> quoted\n\n| Head |\n|---|\n| cell |\n\n"
            + "> [!NOTE]\n> called\n\n<p align=\"center\">raw</p>\n"
        func open(_ name: String) -> Page {
            let file = folder.appendingPathComponent(name)
            if !fm.fileExists(atPath: file.path) { try? source.write(to: file, atomically: true, encoding: .utf8) }
            let page = Page("")
            page.controller.load(text: source, filename: name, url: file)
            return page
        }
        func font(_ needle: String, on page: Page) -> NSFont? {
            let at = (page.view.string as NSString).range(of: needle).location
            return at == NSNotFound ? nil : page.view.textStorage?.attribute(.font, at: at, effectiveRange: nil) as? NSFont
        }
        func family(_ needle: String, on page: Page) -> String? { font(needle, on: page)?.familyName }
        func fields(_ view: NSView) -> [LinkField] { view.subviews.flatMap { ($0 as? LinkField).map { [$0] } ?? fields($0) } }
        /// The fonts of the two table cells, the callout's body and the HTML paragraph.
        func widgetFamilies(_ page: Page) -> [String] {
            page.controller.widgets.liveViews.flatMap(fields).compactMap { field in
                let text = field.attributedStringValue
                return text.length == 0 ? nil : (text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.familyName
            }
        }
        func fontStep(_ page: Page) -> Palette {
            let menu = Palette(page: page.controller, workspace: .constant(Workspace()))
            menu.query = "font for this file"
            menu.submit()
            return menu
        }
        func pick(_ name: String, on page: Page) {
            let menu = fontStep(page)
            menu.query = name
            guard menu.step == .fileFont, let index = menu.rows.firstIndex(where: { $0.title == name }) else {
                return expect(false, "the palette offers \(name) for this file", "\(menu.step) \(menu.rows.prefix(5).map(\.title))")
            }
            menu.selected = index
            menu.submit()
        }

        let untitled = Page(source)
        expect(!Palette(page: untitled.controller, workspace: .constant(Workspace())).rows.contains { $0.id == "fileFont" },
               "a page with no file has no font of its own to choose")

        let page = open("mine.md"), other = open("other.md")
        let opened = fontStep(page)
        expect(opened.step == .fileFont && opened.rows[opened.selected].title == "Use Global Font", "a file follows the global font until it's given one")
        opened.query = "Helvetica"
        opened.query = "Palatino"
        // The preview waits for a pause in typing (100 ms); under a full run's load 0.2 s wasn't always enough.
        let previewBy = Date().addingTimeInterval(3)
        while family("Words", on: page) != "Palatino" && Date() < previewBy { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        expect(family("Words", on: page) == "Palatino" && page.controller.pageOptions.fontFamily == nil &&
               family("Words", on: other) == "Georgia" && app.typography == style, "a paused font choice previews on one page without saving")
        opened.back()
        expect(family("Words", on: page) == "Georgia", "Escape restores the original font")
        let selection = (page.view.string as NSString).range(of: "Words")
        page.view.setSelectedRange(selection)
        pick("Palatino", on: page)
        expect(page.view.selectedRange() == selection, "setting a file font keeps the selection")
        expect(page.controller.pageOptions.fontFamily == "Palatino" && app.typography == style, "the choice is the file's, and the setting stays")
        for word in ["Top", "Words", "bold", "italic", "item", "quoted"] {
            expect(family(word, on: page) == "Palatino", "“\(word)” is in the file's font", "\(String(describing: font(word, on: page)))")
        }
        let traits = NSFontManager.shared
        expect(font("bold", on: page).map { traits.traits(of: $0).contains(.boldFontMask) } == true
               && font("italic", on: page).map { traits.traits(of: $0).contains(.italicFontMask) } == true, "bold and italic stay so in it")
        expect(family("Part", on: page) == "Helvetica" && family("code", on: page) == "Menlo", "a heading's own font and the code font come first",
               "\(String(describing: family("Part", on: page))) \(String(describing: family("code", on: page)))")
        let shown = widgetFamilies(page)
        expect(shown.count >= 4 && Set(shown) == ["Palatino"], "tables, callouts and HTML are in it too", "\(shown)")
        expect(page.saved.isEmpty && page.controller.sourceText == source, "choosing a font doesn't edit the file", page.saved)
        let again = fontStep(page)
        expect(again.rows[again.selected].title == "Palatino" && again.rows[again.selected].ticked == true, "the palette opens on the file's font next time")

        app.typography.text = "Helvetica"
        page.controller.rebuild(keepUndo: true)
        other.controller.rebuild(keepUndo: true)
        expect(family("Words", on: page) == "Palatino" && family("Words", on: other) == "Helvetica" && Set(widgetFamilies(other)) == ["Helvetica"],
               "another page follows the setting, which this file's font stands over", "\(String(describing: family("Words", on: other))) \(widgetFamilies(other))")
        app.typography = style

        let wasDark = page.controller.theme.isDark
        page.controller.setTheme(dark: !wasDark)
        expect(page.controller.theme.isDark != wasDark && family("Words", on: page) == "Palatino", "a theme change keeps it")

        page.type("!", after: "Words")
        page.pressReturn(after: "item")
        page.type("next")
        expect(family("!", on: page) == "Palatino" && family("next", on: page) == "Palatino", "what's typed is in it")
        expectSaved(page, source.replacingOccurrences(of: "Words", with: "Words!").replacingOccurrences(of: "- item", with: "- item\n- next"),
                    "and is all that changes in the file")
        page.view.setSelectedRange((page.view.string as NSString).range(of: "Words"))
        page.controller.toggleTrait(.boldFontMask)
        expect(font("Words", on: page).map { $0.familyName == "Palatino" && traits.traits(of: $0).contains(.boldFontMask) } == true, "Bold keeps it")
        page.controller.clearFormatting()
        expect(family("Words", on: page) == "Palatino", "Clear Formatting keeps it")

        // A cell shows its Markdown while the caret is in it.
        if let table = page.controller.widgets.liveViews.compactMap({ $0 as? TableBlockView }).first, let cell = fields(table).last {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = table
            window.makeFirstResponder(cell)
            let editor = cell.currentEditor() as? NSTextView
            let typed = editor.flatMap { $0.string.isEmpty ? nil : $0.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont }
            expect(typed?.familyName == "Palatino", "a table cell is edited in it", "\(String(describing: typed))")
            window.makeFirstResponder(nil)
            finishQueuedWork()
        } else {
            expect(false, "the page has a table cell to edit")
        }

        let reopened = open("mine.md")
        expect(family("Words", on: reopened) == "Palatino", "the file has it when it's opened again", "\(String(describing: family("Words", on: reopened)))")
        pick("System Font", on: page)
        expect(family("Words", on: page) == NSFont.systemFont(ofSize: 16).familyName, "a file can have the system's font under another global one",
               "\(String(describing: family("Words", on: page)))")
        pick("Use Global Font", on: page)
        expect(page.controller.pageOptions.fontFamily == nil && family("Words", on: page) == "Georgia" && Set(widgetFamilies(page)) == ["Georgia"],
               "Use Global Font takes the file back to the setting", "\(String(describing: family("Words", on: page))) \(widgetFamilies(page))")
    }
}
#endif
