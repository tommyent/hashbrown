#if APP_CHECKS
import AppKit
import SwiftUI

extension AppChecks {
    static func checkCustomThemes() {
        let app = AppState.shared
        let before = (app.appearance, app.lightTheme, app.darkTheme)
        defer { app.appearance = before.0; app.lightTheme = before.1; app.darkTheme = before.2 }
        let source = #"{"id":"cove","name":"Cove Test","light":{"paper":"ffffff","ink":"101010","accent":"036269"}}"#
        do {
            let file = try ThemeFile(data: Data(source.utf8))
            defer { app.removeTheme(file.id) }
            app.appearance = .paper
            let block = "```json\n\(source)\n```\n"
            let draft = Page("# Sample\n\n" + block)
            let picker = Palette(page: draft.controller, workspace: .constant(Workspace()))
            picker.query = "theme guide"
            expect(picker.rows.first?.id == "themeGuide", "the bundled guide is discoverable")
            picker.query = "apply theme"
            expect(picker.rows.first?.id == "applyTheme", "the page offers its theme block")
            picker.submit()
            expect(app.lightTheme == file.id && draft.saved.isEmpty, "applying the block does not edit the draft")
            app.lightTheme = before.1
            let ambiguous = Page(block + "\n" + block)
            expect(ambiguous.controller.themeDraft == nil, "never guess which of two JSON blocks to use")
            app.installTheme(file, forDark: true)
            expect(app.theme(dark: true).id == file.id && !app.theme(dark: true).isDark, "one look works in either slot")
            let page = Page("Notes\n")
            let initial = page.controller.theme
            let palette = Palette(page: page.controller, workspace: .constant(Workspace()), start: .themes)
            palette.query = "Cove Test"
            expect(palette.rows.map(\.id) == [file.id] && page.controller.theme.id == file.id && app.lightTheme == before.1,
                   "filtering previews the custom theme on this page only")
            palette.query = "Cove Test missing"
            expect(page.controller.theme == initial, "an empty result restores the page")
            palette.query = "Cove Test"
            palette.back()
            expect(page.controller.theme == initial && app.lightTheme == before.1, "Escape restores the previous theme")
            let keep = Palette(page: page.controller, workspace: .constant(Workspace()), start: .themes)
            keep.query = "Cove Test"
            keep.submit()
            expect(app.lightTheme == file.id, "Return selects the displayed look")

            let replacement = try ThemeFile(data: Data(source.replacingOccurrences(of: "Cove Test", with: "Cove II").utf8))
            app.installTheme(replacement, forDark: false)
            let saved = UserDefaults.hashbrown.dictionary(forKey: "customThemes")?[file.id] as? Data
            expect(saved == replacement.data && app.theme(dark: true).name == "Cove II", "reimport replaces both looks by id")
            let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Hashbrown/ql.json")
            func quickLookThemes() throws -> [String: String]? {
                let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
                return json?["customThemes"] as? [String: String]
            }
            let active = try quickLookThemes()
            expect(active?[file.id] == replacement.data.base64EncodedString(), "Quick Look receives the selected colors")
            app.removeTheme(file.id)
            let remaining = try quickLookThemes()
            expect(app.lightTheme == HBTheme.defaultLightID && app.darkTheme == HBTheme.defaultDarkID
                   && !app.recentThemes.contains(file.id) && remaining?[file.id] == nil && app.pair(file.id) == nil,
                   "removing the theme restores both defaults, recents and Quick Look")
            expect(page.saved.isEmpty, "choosing colors never edits the Markdown")
        } catch {
            expect(false, "import a custom theme and share it with Quick Look", "\(error)")
        }
    }
}
#endif
