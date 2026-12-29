import Foundation

/// The file keeps the exact spelling, including spaces around the alias.
public struct WikiLink: Equatable, Sendable {
    public let source: String
    public let page: String
    public let heading: String?
    public let words: String

    public init?(_ source: String) {
        guard source.hasPrefix("[["), source.hasSuffix("]]"), source.count > 4 else { return nil }
        let content = source.dropFirst(2).dropLast(2)
        guard !content.contains(where: { $0.isNewline || $0 == "[" || $0 == "]" }) else { return nil }
        let parts = content.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        let target = parts[0].trimmingCharacters(in: .whitespaces)
        guard !target.isEmpty, !target.hasPrefix("/") else { return nil }
        let address = target.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        page = address[0].trimmingCharacters(in: .whitespaces)
        guard !page.contains(":"), !page.contains("\\"),
              !page.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        heading = address.count == 2 ? address[1].trimmingCharacters(in: .whitespaces) : nil
        words = parts.count == 2 ? parts[1].trimmingCharacters(in: .whitespaces) : target
        guard !words.isEmpty, heading != "" else { return nil }
        self.source = source
    }

    /// Editing a link's words keeps the destination, just like a Markdown link.
    func showing(_ label: [MDInline]) -> MDInline {
        if label.count == 1 {
            switch label[0] {
            case .strong(let inner): return .strong([showing(inner)])
            case .emphasis(let inner): return .emphasis([showing(inner)])
            case .strike(let inner): return .strike([showing(inner)])
            default: break
            }
        }
        let text = label.plain
        if text == words { return .wiki(self) }
        let destination = page + (heading.map { "#" + $0 } ?? "")
        guard let changed = WikiLink("[[\(destination)|\(text)]]") else { return .text(text) }
        return .wiki(changed)
    }
}

/// A snapshot of the Markdown files the caller has chosen to include. A target is never a path to open directly.
public struct WikiFiles: Sendable {
    public private(set) var files: [URL]
    private var byName: [String: [URL]]

    public init(_ urls: [URL]) {
        var seen = Set<String>()
        var index: [String: [URL]] = [:]
        files = urls.filter { file in
            guard FilePrep.markdownExtensions.contains(file.pathExtension.lowercased()), seen.insert(file.path).inserted else { return false }
            index[file.deletingPathExtension().lastPathComponent.lowercased(), default: []].append(file)
            return true
        }
        byName = index
    }

    /// These files and `urls`, without indexing these again: Check Links asks for every folder it reaches.
    public func adding(_ urls: [URL]) -> WikiFiles {
        var all = self
        for file in WikiFiles(urls).files {
            let name = file.deletingPathExtension().lastPathComponent.lowercased()
            if byName[name]?.contains(where: { $0.path == file.path }) == true { continue }
            all.files.append(file)
            all.byName[name, default: []].append(file)
        }
        return all
    }

    public static func beside(_ base: URL) -> [URL] {
        let root = URL(fileURLWithPath: FolderScan.real(base), isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                                                  options: .skipsHiddenFiles)) ?? []
        return files.filter { FilePrep.markdownExtensions.contains($0.pathExtension.lowercased()) && regular($0) }
    }

    private static func regular(_ file: URL) -> Bool {
        let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return values?.isRegularFile == true && values?.isSymbolicLink == false
    }

    public func matches(_ link: WikiLink, beside base: URL?) -> [URL] {
        let path = link.page.lowercased() as NSString
        let explicit = FilePrep.markdownExtensions.contains(path.pathExtension)
        let bare = explicit ? path.deletingPathExtension : path as String
        let name = (bare as NSString).lastPathComponent
        guard let possible = byName[name] else { return [] }
        let suffix = "/" + (path as String)
        let candidates = possible.filter { file in
            let target = explicit ? file : file.deletingPathExtension()
            return target.path.lowercased().hasSuffix(suffix) && Self.regular(file)
        }
        guard candidates.count > 1, let base else { return candidates }
        let sibling = FolderScan.real(base).lowercased() + suffix
        let local = candidates.filter { (explicit ? $0 : $0.deletingPathExtension()).path.lowercased() == sibling }
        return local.isEmpty ? candidates : local
    }

    /// Read each saved note once, skipping code examples and pictures by using the Markdown parser.
    public func backlinks(to current: URL) -> [URL] {
        let destination = FolderScan.real(current)
        let standardized = URL(fileURLWithPath: destination).standardizedFileURL.path
        var results = [URL]()
        for file in files {
            if Task.isCancelled { break }
            guard file.path != destination, Self.regular(file), let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { continue }
            let text = FilePrep.decode(data)
            guard text.contains("[") || text.contains("<") else { continue }
            let folder = file.deletingLastPathComponent()
            let links = LinkCheck.links(in: MDDocument.parse(text))
            if links.contains(where: { link in
                guard !link.image else { return false }
                if let wiki = WikiLink(link.target) {
                    let choices = matches(wiki, beside: folder)
                    return choices.count == 1 && choices[0].path == destination
                }
                let path = LinkCheck.lineTarget(link.target)?.path ?? link.target
                guard let target = LinkCheck.file(for: path, base: folder) else { return false }
                return target.url.path == standardized
            }) { results.append(file) }
        }
        return results
    }
}
