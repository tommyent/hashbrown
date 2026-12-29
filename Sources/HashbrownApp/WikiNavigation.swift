import AppKit

/// Take the sidebar's snapshot on the main actor. Walk a cold folder and read notes only on demand, off it.
struct WikiScope: Sendable {
    let base: URL?
    let folders: [URL]
    let hidden: Set<URL>
    let trees: [URL: FolderNode]

    @MainActor init(_ page: PageController) {
        base = page.baseURL
        folders = page.workspaceFolders
        hidden = page.workspaceTrees?.hidden ?? []
        trees = page.workspaceTrees?.trees ?? [:]
    }

    func workspaceNotes() -> WikiFiles {
        var files = [URL]()
        for folder in folders {
            if Task.isCancelled { break }
            files += (trees[folder] ?? FolderScan.scan(folder, hidden: hidden)).files
        }
        return WikiFiles(files)
    }

    func containsHidden(_ path: String) -> Bool {
        hidden.contains { path == $0.path || path.hasPrefix($0.path + "/") }
    }

    func notes() -> WikiFiles {
        notes(beside: base, workspace: workspaceNotes())
    }

    func notes(beside base: URL?, workspace: WikiFiles) -> WikiFiles {
        guard let base, !containsHidden(FolderScan.real(base)) else { return workspace }
        return workspace.adding(WikiFiles.beside(base))
    }
}

extension PageController {
    func openWiki(_ link: WikiLink) {
        if link.page.isEmpty, let heading = link.heading {
            scrollToHeading(heading)
            return
        }
        let scope = WikiScope(self)
        let current = fileURL
        let newTab = NSApp.currentEvent?.modifierFlags.contains(.command) == true
        Task { [weak self] in
            let matches = await Task.detached(priority: .userInitiated) {
                scope.notes().matches(link, beside: scope.base)
            }.value
            guard let self, self.fileURL == current, self.workspaceFolders == scope.folders,
                  (self.workspaceTrees?.hidden ?? []) == scope.hidden else { return }
            if matches.count == 1, let file = matches.first {
                if let current, file.path == FolderScan.real(current) {
                    if let heading = link.heading { self.scrollToHeading(heading) }
                } else {
                    self.openFile?(file, link.heading.map(Anchor.heading), newTab)
                }
            } else if let window = self.textView?.window {
                let alert = NSAlert()
                if matches.isEmpty {
                    alert.messageText = "No note named “\(link.page)”"
                    alert.informativeText = "Check the spelling or add the folder containing the note to this window."
                } else {
                    alert.messageText = "Several notes match “\(link.page)”"
                    alert.informativeText = "Include the folder name in the link.\n\n" + matches.prefix(5).map(\.path).joined(separator: "\n")
                }
                _ = await alert.beginSheetModal(for: window)
            }
        }
    }
}
