import Foundation

/// What Check Links found, on the page and in the Markdown files its links lead to.
struct LinkReport: Identifiable, Sendable {
    let id = UUID()
    var issues: [LinkIssue] = []
    var files = 0
    var total = 0
    var webLinks: [DocumentLink] = []
    var checkingFiles = true
    var checkedWeb = false
    var checkingWeb = false

    /// Checks the page, then every Markdown file a link leads to, each once. Web addresses are only collected.
    mutating func follow(_ page: MDDocument, file: URL?, scope: WikiScope) {
        var headings: [String: Set<String>] = [:]
        var seen: Set<String> = []
        var waiting: ArraySlice<(file: URL, link: DocumentLink)> = []
        lazy var workspace = scope.workspaceNotes()
        var nearby: (folder: URL?, notes: WikiFiles)?

        func check(_ page: MDDocument, path: String?, source: URL?) {
            let folder = source?.deletingLastPathComponent() ?? scope.base
            let own = LinkCheck.anchors(in: page)
            if let path {
                headings[path] = own
                seen.insert(path)
            }
            let links = LinkCheck.links(in: page)
            files += 1
            total += links.count
            if links.contains(where: { $0.target.hasPrefix("[[") }), nearby == nil || nearby?.folder != folder {
                nearby = (folder, scope.notes(beside: folder, workspace: workspace))
            }
            for (place, var link) in links.enumerated() where !Task.isCancelled {
                link.source = source
                link.place = place
                if LinkCheck.isWeb(link.target) {
                    webLinks.append(link)
                    continue
                }
                if let problem = LinkCheck.problem(with: link.target, base: folder, own: own, others: &headings, wikiFiles: nearby?.notes) {
                    issues.append(LinkIssue(link: link, problem: problem))
                }
                guard !link.image, let target = LinkCheck.destination(of: link.target, base: folder, wikiFiles: nearby?.notes),
                      FilePrep.detect(filename: target.lastPathComponent).isMarkdown else { continue }
                let file = URL(fileURLWithPath: FolderScan.real(target))
                // A folder hidden from the sidebar is still there to link to; its notes aren't followed.
                guard !scope.containsHidden(file.path), WikiFiles.regular(file), seen.insert(file.path).inserted else { continue }
                waiting.append((file, link))
            }
        }

        // The page as it stands, first: a link back to it must not bring in the saved copy, without its edits.
        check(page, path: file.map(FolderScan.real), source: nil)
        while let (file, link) = waiting.popFirst(), !Task.isCancelled {
            if let data = try? Data(contentsOf: file, options: .mappedIfSafe) {
                check(MDDocument.parse(FilePrep.decode(data)), path: file.path, source: file)
            } else {
                issues.append(LinkIssue(link: link, problem: "Couldn’t read \(file.lastPathComponent)"))
            }
        }
        checkingFiles = false
    }
}
