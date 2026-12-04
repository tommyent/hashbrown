import Foundation

/// Hashbrown's identifiers. Before 1.0 went out they were under dev.hashbrown, a domain that isn't Hashbrown's.
public enum AppIdentity {
    public static let bundle = "com.tommyent.hashbrown"
    public static let quickLook = bundle + ".quicklook"
    public static let bundleBefore = "dev.hashbrown.app"
    public static let quickLookBefore = bundleBefore + ".quicklook"

    /// Copies the settings kept under the old identifier, once, so workspaces, the key, themes, zoom and the
    /// rest outlive the change. A setting already made under the new identifier wins, and the old settings stay
    /// where they are, for a copy of the old app that's still around. Returns whether there were any to copy.
    @discardableResult
    public static func carryOverSettings(from old: String = bundleBefore, to new: String = bundle) -> Bool {
        let defaults = UserDefaults.standard
        let before = defaults.persistentDomain(forName: old) ?? [:]
        guard let mine = carriedOver(before, into: defaults.persistentDomain(forName: new) ?? [:]) else { return false }
        defaults.setPersistentDomain(mine, forName: new)
        return !before.isEmpty
    }

    /// The new identifier's settings once the old ones have come over, marked so it isn't done twice. Nil if
    /// it has been done. Apart from `carryOverSettings` so it can be tested without writing settings files:
    /// macOS keeps an empty file in Preferences for every name a test has used.
    static func carriedOver(_ before: [String: Any], into mine: [String: Any]) -> [String: Any]? {
        guard mine["HBCarriedOver"] == nil else { return nil }
        var mine = mine
        mine.merge(before) { current, _ in current }
        mine["HBCarriedOver"] = true
        return mine
    }
}
