import AppKit
import Foundation
import UniformTypeIdentifiers

extension UserDefaults {
    /// Where the app keeps its own settings: the standard ones. The checks point it at a file in a folder of
    /// their own before anything reads it, so a check run never reads or writes the settings of whoever
    /// runs it. Keys AppKit reads (`register(defaults:)` at launch) stay on `.standard`.
    static var hashbrown = UserDefaults.standard
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()
    /// Turn on only after the supporter and purchase pages below contain real published values.
    static var supporterReady = false

    @Published var spaceBelow: Bool { didSet { persist(); broadcast() } }
    /// Floating word count pill in the bottom-trailing corner of the page. Off by default.
    @Published var showWordCount: Bool { didSet { persist(); NotificationCenter.default.post(name: Self.wordCountVisibilityChanged, object: nil) } }
    static let wordCountVisibilityChanged = Notification.Name("hbWordCountVisibility")
    /// Continuous spell checking while editing prose pages, table cells, and callouts. On by default.
    @Published var checkSpellingWhileTyping: Bool { didSet { persist(); NotificationCenter.default.post(name: Self.spellCheckingChanged, object: nil) } }
    static let spellCheckingChanged = Notification.Name("hbSpellChecking")
    /// Off, a document can't reach the servers its images are on, which would learn it was opened.
    @Published var remoteImages: Bool { didSet { persist() } }
    @Published var appearance: Appearance { didSet { persist(); persistQL() } }
    /// Whether the Mac is in Dark Mode. Match System gives windows this look by name: SwiftUI's
    /// `preferredColorScheme(nil)` kept the look picked before it (seen on m1, macOS 26.5).
    @Published private(set) var macIsDark = false
    /// Whether pages show their dark theme: the setting's answer, or the Mac's under Match System.
    var showsDark: Bool { appearance == .dark || (appearance == .system && macIsDark) }
    private var macLook: NSKeyValueObservation?

    /// Follows the Mac's look from launch on (`NSApp` is there by then).
    func watchMacLook() {
        macLook = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { app, _ in
            let dark = app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            MainActor.assumeIsolated { if AppState.shared.macIsDark != dark { AppState.shared.macIsDark = dark } }
        }
    }
    @Published private(set) var importedThemes: [String: ThemeFile]
    /// The theme used when the page is light, and the one used when it's dark (HBTheme ids).
    @Published var lightTheme: String { didSet { persist(); persistQL(); remember(lightTheme) } }
    @Published var darkTheme: String { didSet { persist(); persistQL(); remember(darkTheme) } }
    /// The themes chosen last, newest first, for View › Theme (ids; five at most).
    @Published private(set) var recentThemes: [String] { didSet { defaults.set(recentThemes, forKey: "recentThemes") } }
    /// The Settings tab showing, so View › Theme › All Themes… can open Appearance.
    @Published var settingsTab = SettingsTab.general
    @Published var typography = Typography.load(from: .hashbrown) {
        didSet { defaults.set(try? JSONEncoder().encode(typography), forKey: "typography") }
    }
    @Published var qlMarkdown: Bool { didSet { persistQL() } }
    @Published var qlQuarto: Bool { didSet { persistQL() } }
    @Published var qlJSON: Bool { didSet { persistQL() } }
    @Published var qlYAML: Bool { didSet { persistQL() } }
    @Published var qlCSV: Bool { didSet { persistQL() } }
    @Published var qlPlain: Bool { didSet { persistQL() } }
    @Published private(set) var licenseKey: String
    /// Who the stored key belongs to, if it's genuine. It's checked at every launch, so nothing but a signed
    /// key hides the supporter's spot. Everything else is free for everyone.
    @Published private(set) var license: License?
    @Published var quickLookStatus = "Checking…"
    static let templatesFolderKey = "templatesFolder"
    /// One templates folder for the app (New from Template…), stored in the app's settings.
    @Published var templatesFolder: URL? {
        didSet {
            if let path = templatesFolder?.standardizedFileURL.path {
                defaults.set(path, forKey: Self.templatesFolderKey)
            } else {
                defaults.removeObject(forKey: Self.templatesFolderKey)
            }
        }
    }
    static let defaultFolderKey = "defaultFolder"
    /// Where Hashbrown keeps files of its own: copies of agents' temporary files (`From agents/`), and where a new
    /// page is saved first. `~/Documents/Hashbrown` until another is chosen; made when something goes in it.
    @Published var defaultFolder: URL {
        didSet { defaults.set(defaultFolder.standardizedFileURL.path, forKey: Self.defaultFolderKey) }
    }
    /// Saved workspaces, sorted by name, for File → Open Workspace and the Dock menu.
    @Published private(set) var workspaces: [Workspace] {
        didSet { defaults.set(try? JSONEncoder().encode(workspaces), forKey: "workspaces") }
    }

    /// Whether the page is light or dark. Light and Dark pin it; System follows the Mac. ("paper" is what
    /// Light was stored as before there were themes to choose.)
    enum Appearance: String, CaseIterable, Identifiable {
        case system, paper, dark
        var id: String { rawValue }
        var title: String {
            switch self {
            case .system: "Match System"
            case .paper: "Light"
            case .dark: "Dark"
            }
        }
    }

    private let defaults = UserDefaults.hashbrown

    private init() {
        spaceBelow = defaults.bool(forKey: "spaceBelow")
        showWordCount = defaults.bool(forKey: "showWordCount")
        checkSpellingWhileTyping = defaults.object(forKey: "checkSpellingWhileTyping") as? Bool ?? true
        remoteImages = defaults.object(forKey: "remoteImages") as? Bool ?? true
        appearance = Appearance(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system
        // By the id the theme has now: a choice stored before the themes changed names is still the same theme.
        let files = (defaults.dictionary(forKey: "customThemes") ?? [:])
            .compactMapValues { ($0 as? Data).flatMap { try? ThemeFile(data: $0) } }
            .filter { $0.key == $0.value.id }
        importedThemes = files
        let lightID = defaults.string(forKey: "lightTheme")
        let darkID = defaults.string(forKey: "darkTheme")
        let light = files[lightID ?? ""]?.id ?? HBTheme.named(lightID, dark: false).id
        let dark = files[darkID ?? ""]?.id ?? HBTheme.named(darkID, dark: true).id
        lightTheme = light
        darkTheme = dark
        // Until something is chosen, the two in use.
        let recent = defaults.stringArray(forKey: "recentThemes") ?? []
        recentThemes = recent.isEmpty ? (light == dark ? [light] : [light, dark]) : recent
        qlMarkdown = defaults.object(forKey: "qlMarkdown") as? Bool ?? true
        qlQuarto = defaults.object(forKey: "qlQuarto") as? Bool ?? true
        qlJSON = defaults.object(forKey: "qlJSON") as? Bool ?? true
        qlYAML = defaults.object(forKey: "qlYAML") as? Bool ?? true
        qlCSV = defaults.object(forKey: "qlCSV") as? Bool ?? true
        qlPlain = defaults.object(forKey: "qlPlain") as? Bool ?? true
        workspaces = defaults.data(forKey: "workspaces").flatMap { try? JSONDecoder().decode([Workspace].self, from: $0) } ?? []
        templatesFolder = defaults.string(forKey: Self.templatesFolderKey).map { URL(fileURLWithPath: $0, isDirectory: true) }
        defaultFolder = defaults.string(forKey: Self.defaultFolderKey).map { URL(fileURLWithPath: $0, isDirectory: true) } ?? AgentFiles.defaultFolder()
        licenseKey = defaults.string(forKey: "licenseKey") ?? ""
        license = LicenseKey.verify(licenseKey)
        // Left by the checksum keys before signed ones. (`automaticUpdates`, the update switch before Sparkle,
        // is carried over at launch: `Updates.carriedOver`.)
        for old in ["licenseActivated", "machines", "machineID", "trialStart"] { defaults.removeObject(forKey: old) }
        // Quick Look reads its settings from a file; rewrite it so it matches these, whatever wrote it last.
        persistQL()
    }

    /// The chosen theme for a light or a dark page.
    func theme(dark: Bool) -> HBTheme {
        let id = dark ? darkTheme : lightTheme
        return importedThemes[id]?.look(dark: dark) ?? HBTheme.named(id, dark: dark)
    }

    func installTheme(_ file: ThemeFile, forDark dark: Bool) {
        importedThemes[file.id] = file
        defaults.set(importedThemes.mapValues(\.data), forKey: "customThemes")
        if dark { darkTheme = file.id } else { lightTheme = file.id }
    }

    func removeTheme(_ id: String) {
        guard importedThemes.removeValue(forKey: id) != nil else { return }
        defaults.set(importedThemes.mapValues(\.data), forKey: "customThemes")
        if lightTheme == id { lightTheme = HBTheme.defaultLightID }
        if darkTheme == id { darkTheme = HBTheme.defaultDarkID }
        recentThemes.removeAll { $0 == id }
    }

    /// Picks a theme and shows it now: a dark theme chosen on a light page pins the page dark, and the other
    /// way round. While the page already matches, Match System stays on.
    func choose(_ theme: HBTheme, showingDark: Bool) {
        if theme.isDark { darkTheme = theme.id } else { lightTheme = theme.id }
        if theme.isDark != showingDark { appearance = theme.isDark ? .dark : .paper }
    }

    var licenseActivated: Bool { license != nil }
    var showsSupporter: Bool { Self.supporterReady && license == nil }

    /// Stores a key if it's genuine. Returns what to tell the person if it isn't.
    func activate(_ raw: String) -> String? {
        let key = LicenseKey.normalize(raw)
        guard let found = LicenseKey.verify(key) else {
            return "That isn’t a Hashbrown key. Paste the whole key from your receipt; it starts with HB1."
        }
        licenseKey = key
        license = found
        defaults.set(key, forKey: "licenseKey")
        return nil
    }

    func deactivate() {
        licenseKey = ""
        license = nil
        defaults.removeObject(forKey: "licenseKey")
    }

    /// Where a one-time purchase is made; the page there hands back a key for Settings or the sheet about the
    /// spot. None until that page is published, and Buy a Key… shows only with one.
    static let keyURL: URL? = nil

    /// Saves a named workspace, replacing a saved one of the same name.
    func saveWorkspace(_ workspace: Workspace) {
        guard let name = workspace.name else { return }
        if lastWorkspaceRename?.from == name || lastWorkspaceRename?.to == name { lastWorkspaceRename = nil }
        workspaces.removeAll { $0.name == name }
        workspaces.append(workspace)
        workspaces.sort { ($0.name ?? "").localizedStandardCompare($1.name ?? "") == .orderedAscending }
    }

    /// A window's change to the workspace it shows. One that's been deleted isn't saved again.
    func updateWorkspace(_ workspace: Workspace) {
        guard let index = workspaces.firstIndex(where: { $0.name != nil && $0.name == workspace.name }),
              workspaces[index] != workspace else { return }
        workspaces[index] = workspace
    }

    /// Tracks the latest rename so open windows follow the workspace instead of unlinking it.
    private(set) var lastWorkspaceRename: (from: String, to: String)?

    /// Renames a saved workspace without replacing another saved one of that name.
    @discardableResult
    func renameWorkspace(from old: String, to new: String) -> Bool {
        guard case .success(let trimmed) = Workspace.validateName(new, existing: workspaces, allowing: old),
              trimmed != old,
              let index = workspaces.firstIndex(where: { $0.name == old }) else { return false }
        var updated = workspaces[index]
        updated.name = trimmed
        lastWorkspaceRename = (old, trimmed)
        workspaces[index] = updated
        workspaces.sort { ($0.name ?? "").localizedStandardCompare($1.name ?? "") == .orderedAscending }
        return true
    }

    /// Deletes a saved workspace, and closes the windows showing it: each tab as its Close does, so unsaved edits ask
    /// first (the owner, 2026-12-09: the window stayed open after Delete…). Its folders and files are left alone.
    func deleteWorkspace(named name: String) {
        // Found first: a tab that closes lets the others take the deletion in, and they no longer show it by name.
        let showing = NSApp.windows.filter { WindowTabs.sidebar(of: $0)?.workspace.name == name }
        if lastWorkspaceRename?.from == name || lastWorkspaceRename?.to == name { lastWorkspaceRename = nil }
        workspaces.removeAll { $0.name == name }
        showing.forEach { $0.performClose(nil) }
    }

    func rememberOpenApp(_ path: String) { defaults.set(path, forKey: "lastOpenApp") }

    func makeDefaultForMarkdown() {
        let type = UTType(filenameExtension: "md") ?? .plainText
        Task { try? await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: type) }
    }
    var lastOpenApp: String? { defaults.string(forKey: "lastOpenApp") }

    /// Whether .md files open in Hashbrown now: the app the system opens them with is one with Hashbrown's
    /// identifier. Asked each time Settings shows, since another app can take them back (B8.7).
    static func opensMarkdown(handler: URL? = UTType(filenameExtension: "md").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) },
                              own: String? = Bundle.main.bundleIdentifier) -> Bool {
        guard let own, let handler else { return false }
        return Bundle(url: handler)?.bundleIdentifier == own
    }

    private func persist() {
        defaults.set(spaceBelow, forKey: "spaceBelow")
        defaults.set(showWordCount, forKey: "showWordCount")
        defaults.set(checkSpellingWhileTyping, forKey: "checkSpellingWhileTyping")
        defaults.set(remoteImages, forKey: "remoteImages")
        defaults.set(appearance.rawValue, forKey: "appearance")
        defaults.set(lightTheme, forKey: "lightTheme")
        defaults.set(darkTheme, forKey: "darkTheme")
    }

    static let recentLimit = 5

    private func remember(_ id: String) {
        recentThemes = Array(([id] + recentThemes.filter { $0 != id }).prefix(Self.recentLimit))
    }

    private func broadcast() {
        NotificationCenter.default.post(name: Notification.Name("hbSettings"), object: nil)
    }

    private func persistQL() {
        defaults.set(qlMarkdown, forKey: "qlMarkdown")
        defaults.set(qlQuarto, forKey: "qlQuarto")
        defaults.set(qlJSON, forKey: "qlJSON")
        defaults.set(qlYAML, forKey: "qlYAML")
        defaults.set(qlCSV, forKey: "qlCSV")
        defaults.set(qlPlain, forKey: "qlPlain")
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Hashbrown", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let payload: [String: Any] = [
            "markdown": qlMarkdown, "quarto": qlQuarto, "json": qlJSON,
            "yaml": qlYAML, "csv": qlCSV, "plain": qlPlain,
            "paper": appearance == .paper, "dark": appearance == .dark,
            "lightTheme": lightTheme, "darkTheme": darkTheme,
            "customThemes": importedThemes.filter { $0.key == lightTheme || $0.key == darkTheme }
                .mapValues { $0.data.base64EncodedString() }
        ]
        let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted])
        try? data?.write(to: folder.appendingPathComponent("ql.json"))
        Task { await QuickLookRepair.refreshStatus() }
    }
}

/// The `hashbrown` command inside the app, and the link that puts it on the shell's path.
enum CommandLineTool {
    static var bundled: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/hashbrown") }
    static let link = URL(fileURLWithPath: "/usr/local/bin/hashbrown")

    static var installed: Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == bundled.path
    }

    /// How a script run with osascript ended.
    enum Outcome: Equatable, Sendable { case done, cancelled, failed }

    /// Makes the link's folder if it's missing, then the link. `argv` is the folder, the command and the link: the
    /// paths come in as arguments and `quoted form of` quotes them, so no name can change what the shell runs.
    /// `-h` replaces a link to a folder instead of making the link inside that folder.
    static func script(privileged: Bool) -> [String] {
        ["on run argv",
         "do shell script \"mkdir -p \" & quoted form of item 1 of argv & \" && ln -sfh \" & quoted form of item 2 of argv"
            + " & \" \" & quoted form of item 3 of argv" + (privileged ? " with administrator privileges" : ""),
         "end run"]
    }

    /// Runs an AppleScript with osascript and waits for it to end. With administrator privileges macOS asks for an
    /// administrator's password in a dialog of its own, and Cancel there ends the script with error -128.
    static func osascript(_ lines: [String], _ arguments: [String]) -> Outcome {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = lines.flatMap { ["-e", $0] } + arguments
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return .failed }
        let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return process.terminationStatus == 0 ? .done : said.contains("(-128)") ? .cancelled : .failed
    }

    /// What runs the script as an administrator. The checks put a stand-in here, so they never raise the dialog.
    nonisolated(unsafe) static var asAdministrator: @Sendable ([String]) -> Outcome = { osascript(script(privileged: true), $0) }

    /// Links the command into /usr/local/bin, and says what happened. That folder belongs to the administrator, and
    /// a new Mac doesn't have it, so when Hashbrown can't write there it asks macOS for an administrator's password
    /// (as VS Code and Zed do), off the main thread while the dialog is up.
    static func install(_ tool: URL = bundled, at link: URL = link) async -> String {
        let files = FileManager.default
        guard files.isExecutableFile(atPath: tool.path) else { return "This build of Hashbrown doesn’t include the command-line tool." }
        let done = "Installed. Try `hashbrown --help` in a new Terminal window."
        if (try? files.destinationOfSymbolicLink(atPath: link.path)) == tool.path { return done }
        // Only a link is replaced: a file or folder there may be another program's, which `ln -f` would delete.
        if let kind = (try? files.attributesOfItem(atPath: link.path))?[.type] as? FileAttributeType, kind != .typeSymbolicLink {
            return "\(link.path) is already there and isn’t a link, so it was left alone. Move it away to install."
        }
        let folder = link.deletingLastPathComponent()
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            if (try? files.destinationOfSymbolicLink(atPath: link.path)) != nil { try files.removeItem(at: link) }
            try files.createSymbolicLink(at: link, withDestinationURL: tool)
            return done
        } catch {}
        let run = asAdministrator, arguments = [folder.path, tool.path, link.path]
        switch await Task.detached(operation: { run(arguments) }).value {
        case .done: return done
        case .cancelled: return "Not installed."
        case .failed:
            func quoted(_ path: String) -> String { "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            return "macOS didn’t install it. To install it yourself, run this in Terminal:\n"
                + "sudo mkdir -p \(quoted(folder.path)) && sudo ln -sfh \(quoted(tool.path)) \(quoted(link.path))"
        }
    }
}

enum QuickLookRepair {
    static var appexURL: URL? {
        Bundle.main.bundleURL.appendingPathComponent("Contents/PlugIns/HashbrownQuickLook.appex")
    }

    @MainActor
    static func refreshStatus() async {
        let installed = appexURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        guard installed else {
            AppState.shared.quickLookStatus = "Extension is not inside this build."
            return
        }
        let output = await run("/usr/bin/pluginkit", ["-m", "-i", AppIdentity.quickLook])
        if output.contains("Hashbrown") || output.contains(AppIdentity.quickLook) {
            AppState.shared.quickLookStatus = output.contains("+") || output.contains("!")
                ? "Registered with Finder."
                : "Found, waiting for Finder to enable it."
        } else {
            AppState.shared.quickLookStatus = "Not registered yet."
        }
    }

    /// Launch-time check. Re-registering resets the system Quick Look cache, so it only happens when needed.
    @MainActor
    static func repairIfNeeded() async {
        await refreshStatus()
        if AppState.shared.quickLookStatus == "Not registered yet." { await repair() }
    }

    @MainActor
    static func repair() async {
        guard let appex = appexURL else { return }
        _ = await run("/usr/bin/pluginkit", ["-a", appex.path])
        _ = await run("/usr/bin/qlmanage", ["-r"])
        try? await Task.sleep(nanoseconds: 400_000_000)
        await refreshStatus()
    }

    static func run(_ launch: String, _ arguments: [String]) async -> String {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: launch)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try? process.run()
            // Read before waiting: a process that fills the pipe blocks until someone reads it.
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(data: data, encoding: .utf8) ?? ""
        }.value
    }
}

/// What macOS keeps by identifier, which copying the settings doesn't bring over. Seen on macOS 26.5.1: when
/// this copy replaces the old one, the old Finder preview's registration goes and .md files open here, with
/// nothing done. An old copy still on the disk keeps both, so its preview is taken off the list here, or two
/// would stand side by side. Which app opens .md files is left alone: taking it from the old copy makes macOS
/// ask "use Hashbrown, or keep Hashbrown?", and it comes over by itself once the old copy is gone.
enum OldIdentity {
    @MainActor
    static func handOn() async {
        // Each line ends with the extension's path.
        let listing = await QuickLookRepair.run("/usr/bin/pluginkit", ["-m", "-v", "-i", AppIdentity.quickLookBefore])
        for line in listing.split(separator: "\n") {
            guard let path = line.split(separator: "\t").last, path.hasSuffix(".appex") else { continue }
            _ = await QuickLookRepair.run("/usr/bin/pluginkit", ["-r", String(path)])
        }
    }
}
