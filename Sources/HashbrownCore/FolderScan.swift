import Foundation

/// A Markdown file, or a folder with Markdown somewhere inside it, for the sidebar.
public struct FolderNode: Identifiable, Hashable, Sendable, Codable {
    public let url: URL
    /// nil for a file.
    public let children: [FolderNode]?
    public var id: URL { url }
    public var name: String { url.lastPathComponent }

    public init(url: URL, children: [FolderNode]?) {
        self.url = url
        self.children = children
    }

    /// Every file in the tree, top to bottom.
    public var files: [URL] {
        guard let children else { return [url] }
        return children.flatMap(\.files)
    }

    /// The first file in the tree, top to bottom.
    public var firstFile: URL? {
        guard let children else { return url }
        return children.lazy.compactMap(\.firstFile).first
    }

    /// The nodes from this one down to the file or folder at this URL, or nil if it isn't in the tree.
    public func path(to url: URL) -> [FolderNode]? {
        if self.url == url { return [self] }
        return children?.lazy.compactMap { $0.path(to: url).map { [self] + $0 } }.first
    }
}

/// A folder's tree, and the Git repositories found in it on the way.
public struct FolderListing: Sendable {
    public var tree: FolderNode
    public var repositories: [URL]
}

public enum FolderScan {
    /// The folder and every Markdown file under it (and JSON file, if asked), whether Git ignores it or not:
    /// notes kept out of a public repository on purpose are what the sidebar is for. Folders without any are
    /// left out, except the ones in `keep` while there's no file of any kind under them: folders made with
    /// New Folder…, waiting for their first page. Hidden items, packages (an app's own files) and node_modules
    /// are skipped, and so is every folder in `hidden` (a workspace's Hide Folder), which isn't read at all.
    /// A symlink is never followed into a folder, so a link back up the tree can't loop. A folder that can't
    /// be read comes back empty.
    // shortcut: no limit on how many files it lists; cap it if people add whole disks.
    public static func scan(_ folder: URL, json: Bool = false, html: Bool = false, hidden: Set<URL> = [], keep: Set<URL> = []) -> FolderNode {
        listing(folder, json: json, html: html, hidden: hidden, keep: keep).tree
    }

    /// Where a folder really is, as the system names it: what a scan calls the folders it lists.
    public static func real(_ folder: URL) -> String {
        let real = realpath(folder.path, nil)
        defer { free(real) }
        return real.map { String(cString: $0) } ?? folder.path
    }

    /// Whether a listing of the folder at `root` goes down to the folder at `path`, both as `real` names them:
    /// every folder on the way is one the walk enters. The walk's own tests, so the two can't disagree. A folder
    /// reached only through a link is elsewhere by its real path, and isn't under `root` at all.
    public static func reaches(_ path: String, from root: String, hidden: Set<URL> = []) -> Bool {
        guard path.hasPrefix(root + "/") else { return false }
        let scan = Scan(json: false, html: false, hidden: Set(hidden.map(\.path)), keep: [])
        var way = root
        for part in path.dropFirst(root.count + 1).split(separator: "/").map(String.init) {
            way += "/" + part
            if part == "node_modules" || (part.hasPrefix(".") && !agentFolders.contains(part)) || scan.skips(way, name: part) { return false }
        }
        return true
    }

    public static func listing(_ folder: URL, json: Bool = false, html: Bool = false, hidden: Set<URL> = [], keep: Set<URL> = []) -> FolderListing {
        let scan = Scan(json: json, html: html, hidden: Set(hidden.map(\.path)), keep: Set(keep.map(real)))
        // What's in the folder is named by where it really is, as the system names it (`contentsOfDirectory`
        // does the same for a folder reached through a link): open and hidden folders are remembered by
        // these addresses, and Git names files that way too.
        let path = real(folder)
        guard !scan.hidden.contains(path), !scan.hidden.contains(folder.path) else { return FolderListing(tree: FolderNode(url: folder, children: []), repositories: []) }
        let found = scan.walk(path, depth: 0)
        // A folder inside a repository has no `.git` of its own to be seen by.
        if !scan.repositories.contains(where: { $0.path == path }), let data = GitTool.run(["rev-parse", "--show-toplevel"], in: folder) {
            let top = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !top.isEmpty { scan.note(URL(fileURLWithPath: top, isDirectory: true)) }
        }
        let tree = FolderNode(url: folder, children: scan.nodes(found, at: URL(fileURLWithPath: path, isDirectory: true)))
        return FolderListing(tree: tree, repositories: scan.repositories)
    }

    /// The tree cut down to the files whose path, from the added folder down, holds every word of the query in
    /// the order typed, so a folder's name narrows the list first: "hashbrown agents" keeps AGENTS.md under a
    /// hashbrown folder. A "/" counts as a space, and case doesn't matter. nil when nothing matches.
    public static func filter(_ node: FolderNode, query: String) -> FolderNode? {
        let words = query.split { $0 == "/" || $0.isWhitespace }.map(String.init)
        guard !words.isEmpty else { return node }
        return filter(node, path: "", words: words)
    }

    private static func filter(_ node: FolderNode, path: String, words: [String]) -> FolderNode? {
        let path = path + "/" + node.name
        guard let children = node.children else { return matches(path, words) ? node : nil }
        let kept = children.compactMap { filter($0, path: path, words: words) }
        return kept.isEmpty ? nil : FolderNode(url: node.url, children: kept)
    }

    private static func matches(_ path: String, _ words: [String]) -> Bool {
        var rest = path[...]
        for word in words {
            guard let found = rest.range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) else { return false }
            rest = rest[found.upperBound...]
        }
        return true
    }

    /// Hidden, but where coding agents and GitHub keep their Markdown: instructions, skills, templates.
    static let agentFolders = [".claude", ".codex", ".cursor", ".agents", ".github"]

    /// Whether a change the system reports under a listed folder can alter what the sidebar lists there or
    /// how it marks it. Most can't: a build writing objects, Git packing, an editor's swap file. A scan of
    /// a big folder for each burst of those kept the app at work for as long as anything was building in
    /// it (seen: 14 to 17% of a core, idle, with a folder of projects in the sidebar).
    ///
    /// - `path`: what changed, under `root`.
    /// - `isFolder`: it's a folder.
    /// - `restructured`: it was made, removed, renamed or moved.
    public static func matters(_ path: String, under root: String, isFolder: Bool, restructured: Bool, json: Bool, html: Bool = false) -> Bool {
        guard path.hasPrefix(root + "/") else { return true }
        let parts = path.dropFirst(root.count + 1).split(separator: "/")
        guard let name = parts.last else { return true }
        // Inside a repository's own folder, only what its marks are read from: the index (staging, a
        // commit), HEAD and the branches.
        if let git = parts.firstIndex(of: ".git") {
            let inside = parts[(git + 1)...]
            guard let first = inside.first else { return restructured }
            return inside.count == 1 ? first == "index" || first == "HEAD" : first == "refs"
        }
        // Nothing is listed from the folders the walk never enters.
        for part in parts.dropLast() where part == "node_modules" || (part.hasPrefix(".") && !agentFolders.contains(String(part))) { return false }
        if isFolder {
            // A folder made, removed or moved changes the list if it holds anything; one merely written in doesn't.
            return restructured && name != "node_modules" && !(name.hasPrefix(".") && !agentFolders.contains(String(name)))
        }
        // A file: one the sidebar lists, whatever happened to it (changed, it may gain or lose a mark).
        guard !name.hasPrefix("."), let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        let ending = name[name.index(after: dot)...].lowercased()
        return FilePrep.markdownExtensions.contains(ending) || (json && ending == "json") || (html && (ending == "html" || ending == "htm"))
    }

    /// Finder's order, folders before files: "Note 2" before "Note 10".
    private static func sorted(folders: [FolderNode], files: [FolderNode]) -> [FolderNode] {
        let order = { (a: FolderNode, b: FolderNode) in a.name.localizedStandardCompare(b.name) == .orderedAscending }
        return folders.sorted(by: order) + files.sorted(by: order)
    }

    /// One scan: what it's looking for, what it leaves alone, and the repositories it comes across.
    private final class Scan: @unchecked Sendable {
        /// What a walk finds, by name: a file, or a folder with what's in it.
        indirect enum Found {
            case file(String)
            case folder(String, [Found])
        }

        let json: Bool
        let html: Bool
        /// The paths of the folders a workspace hides.
        let hidden: Set<String>
        /// The paths of the folders to list while they're empty.
        let keep: Set<String>
        private let lock = NSLock()
        private var roots: [URL] = []

        init(json: Bool, html: Bool, hidden: Set<String>, keep: Set<String>) {
            self.json = json
            self.html = html
            self.hidden = hidden
            self.keep = keep
        }

        var repositories: [URL] { lock.withLock { roots } }

        func note(_ root: URL) {
            lock.withLock { if !roots.contains(root) { roots.append(root) } }
        }

        /// Whether a file is one to list, by the end of its name. Read from the name's own bytes: this is
        /// asked of every file there is, and `FilePrep.detect` was a third of a scan.
        func wants(_ name: String) -> Bool {
            let bytes = name.utf8
            guard let dot = bytes.lastIndex(of: UInt8(ascii: ".")), dot != bytes.startIndex else { return false }
            let ending = name[bytes.index(after: dot)...]
            guard (2...8).contains(ending.utf8.count) else { return false }
            let lower = ending.lowercased()
            return FilePrep.markdownExtensions.contains(lower) || (json && lower == "json") || (html && (lower == "html" || lower == "htm"))
        }

        /// The folder at `path`, read with `readdir`, which says what each entry is as it names it. Asking the
        /// system about every entry in turn (`contentsOfDirectory` with resource keys) took two to three
        /// seconds over a folder of projects with 188,000 entries; that is what listing through Git was a way
        /// round, at the price of leaving out what Git ignores. Only folders and the files wanted are looked
        /// at any closer, and the first two levels are read several folders at a time.
        func walk(_ path: String, depth: Int) -> [Found] { walked(path, depth: depth).found }

        /// `vacant`: no file of any kind anywhere under the folder, only folders (names that start with a dot
        /// aside). One of those is listed when it's in `keep` or holds a folder that is, and `found` is then
        /// the folders in it. Not every vacant folder: listing them all put some 640 rows of a vendor tree's
        /// empty folders into a sidebar of projects (measured 2026-12-09).
        private func walked(_ path: String, depth: Int) -> (found: [Found], vacant: Bool) {
            guard let directory = opendir(path) else { return ([], false) }
            var files: [Found] = []
            var folders: [String] = []
            // A file that isn't listed, or a folder that isn't walked.
            var other = false
            while let entry = readdir(directory) {
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
                }
                if name.hasPrefix(".") {
                    // A repository is seen by its `.git`, a folder or (in a worktree) a file.
                    if name == ".git" { note(URL(fileURLWithPath: path, isDirectory: true)) }
                    guard FolderScan.agentFolders.contains(name) else { continue }
                }
                var type = Int32(entry.pointee.d_type)
                if type == DT_UNKNOWN {
                    // Some volumes don't say; ask. A link is never followed.
                    var info = stat()
                    type = lstat(path + "/" + name, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR ? DT_DIR : DT_REG
                }
                if type == DT_DIR {
                    if name != "node_modules" { folders.append(name) } else { other = true }
                } else if wants(name), !isHidden(path + "/" + name) {
                    files.append(.file(name))
                } else {
                    other = true
                }
            }
            closedir(directory)
            let count = folders.count
            folders.removeAll { skips(path + "/" + $0, name: $0) }
            if folders.count < count { other = true }
            var inside = [(found: [Found], vacant: Bool)](repeating: ([], false), count: folders.count)
            if depth < 3, folders.count > 1 {
                DispatchQueue.concurrentPerform(iterations: folders.count) { index in
                    let found = walked(path + "/" + folders[index], depth: depth + 1)
                    lock.withLock { inside[index] = found }
                }
            } else {
                for index in folders.indices { inside[index] = walked(path + "/" + folders[index], depth: depth + 1) }
            }
            let vacant = !other && files.isEmpty && inside.allSatisfy(\.vacant)
            let kept = zip(folders, inside).compactMap { name, folder in
                !folder.found.isEmpty || (folder.vacant && keep.contains(path + "/" + name)) ? Found.folder(name, folder.found) : nil
            }
            return (kept + files, vacant)
        }

        /// Hidden in the Finder by its flag, as `~/Library` is. (Names that start with a dot never get here.)
        private func isHidden(_ path: String) -> Bool {
            var info = stat()
            return lstat(path, &info) == 0 && info.st_flags & UInt32(UF_HIDDEN) != 0
        }

        /// A folder the walk doesn't go into: one the workspace hides, one hidden in the Finder, or a package.
        fileprivate func skips(_ path: String, name: String) -> Bool {
            if hidden.contains(path) || isHidden(path) { return true }
            // shortcut: a package is told by its name's extension (.app, .xcodeproj), so only folders with a
            // dot in their name are asked about; one marked as a package without an extension is walked.
            guard name.contains(".") else { return false }
            return (try? URL(fileURLWithPath: path, isDirectory: true).resourceValues(forKeys: [.isPackageKey]).isPackage) == true
        }

        /// What the walk found in the folder at `url`, as the sidebar's nodes.
        func nodes(_ found: [Found], at url: URL) -> [FolderNode] {
            var folders: [FolderNode] = [], files: [FolderNode] = []
            for item in found {
                switch item {
                case .file(let name):
                    files.append(FolderNode(url: url.appendingPathComponent(name, isDirectory: false), children: nil))
                case .folder(let name, let inside):
                    let child = url.appendingPathComponent(name, isDirectory: true)
                    folders.append(FolderNode(url: child, children: nodes(inside, at: child)))
                }
            }
            return FolderScan.sorted(folders: folders, files: files)
        }
    }
}
