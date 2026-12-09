import Foundation

/// One window's folders, and which of their subfolders are open. Each window keeps its own. A named one is saved
/// (File → Save Workspace) in the app's settings, as JSON under `workspaces`, and the windows showing it keep the
/// saved copy up to date. What a window does with it is in the app (Sidebar.swift).
public struct Workspace: Codable, Equatable {
    public var folders: [URL] = []
    public var expanded: Set<URL> = []
    public var name: String?
    /// Lists `.json` files beside the Markdown (File → Include JSON Files). Off unless turned on: a folder
    /// of projects can hold thousands of them.
    public var includeJSON = false
    public var includeHTML = false
    /// Folders inside the added ones that this workspace leaves out (right-click → Hide Folder): build
    /// output, a vendor's copies. A hidden folder isn't listed, read or watched, nor is anything in it.
    public var hidden: Set<URL> = []
    /// Files pinned at the top of the sidebar, in the order they were pinned. May include files outside
    /// `folders`; a missing file stays on the list and comes back when the file returns.
    public var pinned: [URL] = []

    public init() {}

    /// A workspace saved before there was a JSON switch reads as off, and one saved before folders could
    /// be hidden or files pinned as having none.
    public init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        folders = try saved.decodeIfPresent([URL].self, forKey: .folders) ?? []
        expanded = try saved.decodeIfPresent(Set<URL>.self, forKey: .expanded) ?? []
        name = try saved.decodeIfPresent(String.self, forKey: .name)
        includeJSON = try saved.decodeIfPresent(Bool.self, forKey: .includeJSON) ?? false
        includeHTML = try saved.decodeIfPresent(Bool.self, forKey: .includeHTML) ?? false
        hidden = try saved.decodeIfPresent(Set<URL>.self, forKey: .hidden) ?? []
        pinned = try saved.decodeIfPresent([URL].self, forKey: .pinned) ?? []
    }

    /// The workspaces saved in the app, read from its settings (`settings`, as `defaults` keeps them), for
    /// `hashbrown workspaces`. Nothing is written. None if there are none or they can't be read.
    public static func saved(in settings: [String: Any]? = UserDefaults.standard.persistentDomain(forName: AppIdentity.bundle)) -> [Workspace] {
        (settings?["workspaces"] as? Data).flatMap { try? JSONDecoder().decode([Workspace].self, from: $0) } ?? []
    }
}
