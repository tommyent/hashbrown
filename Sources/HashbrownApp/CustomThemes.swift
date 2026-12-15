import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension ThemeFile {
    var pair: ThemePair { ThemePair(id: id, name: name, light: light, dark: dark) }
}

extension PageController {
    /// Use the edited block directly. The JSON reader's reformatted text is never written to disk.
    var themeDraft: String? {
        guard kind == .markdown else { return nil }
        var draft: String?
        for block in document.blocks {
            guard case .code(_, let language, let text) = block, language?.lowercased() == "json" else { continue }
            guard draft == nil else { return nil }
            draft = text
        }
        return draft
    }
}

extension AppState {
    var importedPairs: [ThemePair] {
        importedThemes.values.map(\.pair).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func pair(_ id: String) -> ThemePair? { importedThemes[id]?.pair ?? ThemePair.named(id) }

    func openThemeGuide() {
        do {
            guard let url = Bundle.main.url(forResource: "themes", withExtension: "md") else {
                throw ThemeFile.Problem("This copy of Hashbrown is missing the theme guide.")
            }
            PendingDocument.prepare(try String(contentsOf: url, encoding: .utf8))
            NSDocumentController.shared.newDocument(nil)
        } catch {
            NSApp.presentError(error)
        }
    }

    func saveExampleTheme() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Harbor.json"
        panel.title = "Save Example Theme"
        panel.message = "Edit the colors in a text editor, then import the file. Change both the ID and the name to keep a separate theme."
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            guard let source = Bundle.main.url(forResource: "Harbor", withExtension: "json") else {
                throw ThemeFile.Problem("This copy of Hashbrown is missing the example theme.")
            }
            try Data(contentsOf: source).write(to: destination, options: .atomic)
        } catch {
            NSApp.presentError(error)
        }
    }

    func importTheme(forDark dark: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.prompt = "Import"
        panel.title = "Import Theme"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        acceptTheme(forDark: dark) { try ThemeFile(url: url) }
    }

    func acceptTheme(forDark dark: Bool, read: () throws -> ThemeFile) {
        do {
            let file = try read()
            guard !(ThemePair.all + importedPairs).contains(where: {
                $0.id != file.id && $0.name.localizedCaseInsensitiveCompare(file.name) == .orderedSame
            }) else {
                throw ThemeFile.Problem("Another theme is named “\(file.name)”. Give this theme a different name in the JSON file.")
            }
            if let old = importedThemes[file.id] {
                let alert = NSAlert()
                alert.messageText = "Replace “\(old.name)” with “\(file.name)”?"
                alert.informativeText = "Both themes have the same ID. Pages using this theme will show the new colors."
                alert.addButton(withTitle: "Replace")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
            }
            installTheme(file, forDark: dark)
        } catch {
            NSApp.presentError(error)
        }
    }

    func confirmRemoval(_ pair: ThemePair) {
        let alert = NSAlert()
        alert.messageText = "Remove “\(pair.name)” from Hashbrown?"
        alert.informativeText = "Pages using this theme will return to their default colors. The JSON file stays where it is."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { removeTheme(pair.id) }
    }
}

struct CustomThemeMenu: View {
    @ObservedObject private var app = AppState.shared
    let forDark: Bool

    var body: some View {
        let pairs = app.importedPairs
        ForEach(pairs) { pair in
            Toggle(isOn: Binding(get: { app.theme(dark: forDark).id == pair.id },
                                 set: { _ in PaintBox.choose(pair, forDark: forDark) })) {
                Label { Text(pair.name) } icon: { Image(nsImage: ThemeMenu.paint(pair)) }
            }
        }
        if !pairs.isEmpty { Divider() }
        Button("Open Theme Guide") { app.openThemeGuide() }
        Button("Import Theme…") { app.importTheme(forDark: forDark) }
        Button("Save Example Theme…") { app.saveExampleTheme() }
        if !pairs.isEmpty {
            Menu("Remove Theme") {
                ForEach(pairs) { pair in
                    Button(pair.name + "…") { app.confirmRemoval(pair) }
                }
            }
        }
    }
}
