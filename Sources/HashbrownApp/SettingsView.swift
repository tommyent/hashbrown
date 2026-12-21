import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "General", appearance = "Appearance", typography = "Typography", quickLook = "Quick Look", commandLine = "Command Line", supporter = "Supporter"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintpalette"
        case .typography: "textformat.size"
        case .quickLook: "eye"
        case .commandLine: "terminal"
        case .supporter: "heart"
        }
    }

    /// The tabs Settings shows: Supporter only once there's a supporter's spot for a key to hide.
    @MainActor static var shown: [SettingsTab] { allCases.filter { $0 != .supporter || AppState.supporterReady } }
}

struct SettingsView: View {
    /// Opens Settings as Hashbrown › Settings… does. The `showSettingsWindow:` action only logged "Please use
    /// SettingsLink for opening the Settings scene" (m1, macOS 26.5), so All Themes… with Settings closed did nothing.
    static func open() {
        guard let menu = NSApp.mainMenu?.items.first?.submenu,
              let item = menu.items.firstIndex(where: { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command }) else { return }
        menu.performActionForItem(at: item)
    }

    @ObservedObject private var app = AppState.shared
    @State private var key = ""
    @State private var message = ""
    @State private var toolMessage = ""
    @State private var opensMarkdown = false
    /// Sparkle keeps this switch itself, in the app's settings.
    @State private var checksForUpdates = Updates.checksAutomatically
    /// One tab's content on its own, at the window's size and without the tabs above it: what the checks
    /// draw off screen to see that nothing is cut off (`AppChecks.checkSettings`, `--settings`).
    var only: SettingsTab?

    /// Every tab is this size, so the tallest (Appearance, with its switch under the paints) decides it. Each
    /// other tab is a grouped form, which keeps
    /// its rows inside the window whatever their words: a plain form grows as wide as its longest caption,
    /// and in a window narrower than that it was cut off at both sides.
    static let size = CGSize(width: 520, height: 516)

    var body: some View {
        Group {
            if let only {
                pane(only)
            } else {
                TabView(selection: $app.settingsTab) {
                    ForEach(SettingsTab.shown) { tab in
                        pane(tab).tabItem { Label(tab.rawValue, systemImage: tab.symbol) }.tag(tab)
                    }
                }
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .onAppear { key = app.licenseKey; Task { await QuickLookRepair.refreshStatus() } }
    }

    @ViewBuilder private func pane(_ tab: SettingsTab) -> some View {
        Group {
            switch tab {
            case .general: general
            case .appearance: PaintBox()
            case .typography: TypographySettings(style: $app.typography)
            case .quickLook: quickLook
            case .commandLine: commandLine
            case .supporter: supporter
            }
        }
        .formStyle(.grouped)
        // The tab's own rows don't scroll: the window is tall enough for the tallest of them.
        .scrollDisabled(true)
    }

    private var general: some View {
        Form {
            Section {
                Toggle(isOn: $app.spaceBelow) {
                    Text("Leave room below the last line")
                    Text("While you’re editing, you can scroll the line you’re typing up off the bottom edge. Off by default.")
                }
                .accessibilityLabel("Leave room below the last line")
                Toggle(isOn: $app.remoteImages) {
                    Text("Load images from the web")
                    Text("A document’s web images come from the servers they’re on, which can tell when it’s opened. Off, they show as links you can open.")
                }
                .accessibilityLabel("Load images from the web")
                Toggle(isOn: $checksForUpdates) {
                    Text("Check for updates automatically")
                    Text("Hashbrown looks for a new version once a day and asks before installing it. Off, it only looks when you choose Check for Updates.")
                }
                .accessibilityLabel("Check for updates automatically")
                .onChange(of: checksForUpdates) { _, on in Updates.checksAutomatically = on }
            }
            Section {
                HStack {
                    Button("Check for Updates Now") { Updates.check() }
                    // Says so when it already is, rather than offering what's done (B8.7).
                    if opensMarkdown {
                        Label("Hashbrown opens .md files", systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Open .md Files in Hashbrown") {
                            app.makeDefaultForMarkdown()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { opensMarkdown = AppState.opensMarkdown() }
                        }
                    }
                }
                .onAppear { opensMarkdown = AppState.opensMarkdown() }
            }
            Section {
                LabeledContent {
                    HStack(spacing: 8) {
                        Text((app.defaultFolder.path as NSString).abbreviatingWithTildeInPath)
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                            .help(app.defaultFolder.path)
                        Button("Choose…") { chooseDefaultFolder() }
                    }
                } label: {
                    Text("Default folder")
                    Text("A new page is saved here first. Copies of agents’ temporary files go in its From agents folder.")
                }
            }
        }
    }

    /// Another default folder. The one there now needn't exist yet: it's made when something goes in it.
    private func chooseDefaultFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Where Hashbrown keeps new pages and copies of agents’ temporary files."
        let current = app.defaultFolder
        panel.directoryURL = FileManager.default.fileExists(atPath: current.path) ? current : current.deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url { app.defaultFolder = url }
    }

    private var quickLook: some View {
        Form {
            Section {
                Toggle("Markdown", isOn: $app.qlMarkdown)
                    .accessibilityLabel("Markdown")
                Toggle("Quarto and R Markdown (.qmd)", isOn: $app.qlQuarto)
                    .accessibilityLabel("Quarto and R Markdown (.qmd)")
                Toggle("JSON", isOn: $app.qlJSON)
                    .accessibilityLabel("JSON")
                Toggle("YAML", isOn: $app.qlYAML)
                    .accessibilityLabel("YAML")
                Toggle("CSV", isOn: $app.qlCSV)
                    .accessibilityLabel("CSV")
                Toggle("Plain text", isOn: $app.qlPlain)
                    .accessibilityLabel("Plain text")
            }
            Section {
                LabeledContent("Extension") { Text(app.quickLookStatus).foregroundStyle(.secondary) }
                Button("Repair Quick Look") { Task { await QuickLookRepair.repair() } }
            } footer: {
                Text("Hashbrown checks its Finder preview each time it opens and registers it again if it’s missing. If Space still shows raw text, repair it here, then log out if another app has claimed .md.")
            }
        }
    }

    private var commandLine: some View {
        Form {
            Section {
                LabeledContent("hashbrown") { Text(toolStatus).foregroundStyle(.secondary) }
                Button(CommandLineTool.installed ? "Install Again" : "Install in /usr/local/bin") { Task { toolMessage = await CommandLineTool.install() } }
                if !toolMessage.isEmpty {
                    Text(toolMessage).font(.caption).textSelection(.enabled)
                }
            } footer: {
                Text("""
                    For scripts and coding agents. `hashbrown check docs` finds links that lead nowhere and exits 1 if there are any; \
                    `hashbrown outline` lists a file’s headings; `hashbrown open notes.md --heading Setup` shows a file here; \
                    `hashbrown pdf` exports one; `hashbrown workspaces` lists your saved workspaces. Add `--json` for output a program can read.
                    """)
            }
        }
    }

    private var toolStatus: String {
        _ = toolMessage
        return CommandLineTool.installed ? "Installed at \(CommandLineTool.link.path)" : "Not installed"
    }

    /// The supporter's spot in the toolbar ("Supported by"), and the key that hides it.
    private var supporter: some View {
        Form {
            Section {
                LabeledContent("Status") { Text(status).foregroundStyle(.secondary) }
                // With its border, as it had: in a grouped form a field is otherwise bare text, and this one is for pasting into.
                TextField("Key", text: $key, prompt: Text("HB1.…"))
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button(AppState.supporterReady ? "Hide the Spot" : "Activate Key") {
                        message = app.activate(key) ?? (AppState.supporterReady ? "The spot is hidden on this Mac. Thank you." : "The key is active on this Mac.")
                    }
                    if AppState.supporterReady, let purchase = AppState.keyURL { Button("Buy a Key…") { NSWorkspace.shared.open(purchase) } }
                    Button("Remove Key from This Mac") { app.deactivate(); key = ""; message = "The key is off this Mac. Use it on another of yours." }
                        .disabled(!app.licenseActivated)
                }
                if !message.isEmpty { Text(message).font(.caption) }
            } footer: {
                Text(AppState.supporterReady
                     ? "Hashbrown is free, including editing. The Supported by spot in the toolbar pays for it: one company takes it for a set time, everyone sees the same one, and it doesn’t track you. A one-time purchase hides it for good on up to three of your Macs."
                     : "Hashbrown is free, including editing. Key purchases are not available yet; you can enter a key you already have.")
            }
        }
    }

    private var status: String {
        if !AppState.supporterReady { return app.license == nil ? "No supporter spot in this build" : "Key active on this Mac" }
        guard let license = app.license else { return "Free, with a supporter in the toolbar" }
        return license.name.isEmpty ? "Spot hidden on this Mac" : "Spot hidden. Licensed to \(license.name)"
    }
}
