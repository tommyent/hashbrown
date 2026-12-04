import Sparkle

/// Sparkle, the updater. Its feed (`SUFeedURL`) and the public half of the key updates are signed with
/// (`SUPublicEDKey`) are in Info.plist; it looks once a day while Settings' switch is on (`SUEnableAutomaticChecks`,
/// on unless turned off), downloads only what that key signed, and asks before installing. Made and started at
/// launch (`start`), so the checks, which draw Settings without launching the app, have no Sparkle in them.
@MainActor
enum Updates {
    private(set) static var controller: SPUStandardUpdaterController?

    static func start() {
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        if let choice = carriedOver(UserDefaults.hashbrown) { controller.updater.automaticallyChecksForUpdates = choice }
        controller.startUpdater()
        self.controller = controller
    }

    /// The switch as Hashbrown kept it before Sparkle (`automaticUpdates`), for Sparkle to keep from now on, so a
    /// Mac that turned checks off keeps them off. Nil when there's none, or when Sparkle already keeps a choice of
    /// its own (`SUEnableAutomaticChecks`), which wins. The old setting goes either way.
    static func carriedOver(_ defaults: UserDefaults) -> Bool? {
        guard let old = defaults.object(forKey: "automaticUpdates") as? Bool else { return nil }
        defaults.removeObject(forKey: "automaticUpdates")
        return defaults.object(forKey: "SUEnableAutomaticChecks") == nil ? old : nil
    }

    /// Settings' switch, which Sparkle keeps in the app's settings.
    static var checksAutomatically: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? true }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    /// Check for Updates…: also brings forward an update already found.
    static func check() { controller?.checkForUpdates(nil) }
}
