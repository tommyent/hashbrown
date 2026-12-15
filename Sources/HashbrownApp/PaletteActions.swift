import AppKit
import SwiftUI

/// The palette's actions on the file, its window's folders, its workspace and its tabs: each one the menu or
/// sidebar command of the same name, offered only where that command would do something.
extension Palette {
    /// Where the Copy rows put what they copy. The checks give it a pasteboard of their own.
    static var pasteboard = NSPasteboard.general

    var actionCommands: [Row] {
        let page = page, workspace = workspace, board = Self.pasteboard
        let space = workspace.wrappedValue
        var rows: [Row] = []

        // Edit → Copy as Markdown, Copy Location, Copy Path; File → Reveal in Finder.
        if page.kind == .markdown, (page.textView?.selectedRange().length ?? 0) > 0 {
            rows.append(Row(id: "copyMarkdown", symbol: "doc.on.clipboard", title: "Copy as Markdown", keywords: "selection source",
                            run: closing { page.copy(page.selectionMarkdown(), to: board) }))
        }
        if let file = page.fileURL {
            if page.kind == .markdown {
                rows.append(Row(id: "copyLocation", symbol: "mappin.and.ellipse", title: "Copy Location", keywords: "line reference agent",
                                run: closing { page.copy(page.selectionLocation(), to: board) }))
            }
            rows.append(Row(id: "copyPath", symbol: "link", title: "Copy Path", keywords: "file",
                            run: closing { page.copy(file.path, to: board) }))
            rows.append(Row(id: "reveal", symbol: "folder", title: "Reveal in Finder", keywords: "show file",
                            run: closing { NSWorkspace.shared.activateFileViewerSelecting([file]) }))
            // File → Pin This File: a file outside the window's folders is pinned too.
            let pinned = space.isPinned(file)
            rows.append(Row(id: "pin", symbol: pinned ? "pin.slash" : "pin", title: pinned ? "Unpin This File" : "Pin This File",
                            keywords: "sidebar", run: closing { workspace.wrappedValue.togglePin(file) }))
        }

        // The sidebar's New File…, New from Template… and New Folder…, in the folder the row names.
        if let folder = newFileFolder {
            let place = "in " + placeName(folder)
            rows.append(Row(id: "newFile", symbol: "doc.badge.plus", title: "New File…", detail: place, keywords: "create markdown note",
                            run: closing {
                guard let file = Workspace.newFile(in: folder) else { return }
                Palette.openCreated(file, in: folder, page: page, workspace: workspace)
            }))
            rows.append(Row(id: "templates", symbol: "doc.on.doc", title: "New from Template", detail: place,
                            opens: .templates, keywords: "create file note choose templates folder"))
            rows.append(Row(id: "newFolder", symbol: "folder.badge.plus", title: "New Folder…", detail: place, keywords: "create",
                            run: closing {
                guard let made = Workspace.newFolder(in: folder) else { return }
                workspace.wrappedValue.unfold(from: folder, to: made.deletingLastPathComponent())
                FolderTrees.scanAll(containing: made)
            }))
        }

        // The sidebar's workspace menu: another saved workspace in this window's sidebar, and Rename… for this one.
        for saved in AppState.shared.workspaces {
            guard let name = saved.name, name != space.name else { continue }
            rows.append(Row(id: "switch " + name, symbol: "arrow.left.arrow.right", title: "Switch to “\(name)” in This Window",
                            keywords: "switch workspace", run: closing { Palette.switchWorkspace(to: saved, page: page, workspace: workspace) }))
        }
        if let name = space.name, AppState.shared.workspaces.contains(where: { $0.name == name }) {
            rows.append(Row(id: "renameWorkspace", symbol: "character.cursor.ibeam", title: "Rename Workspace…", detail: name,
                            run: closing {
                let app = AppState.shared
                if let next = Workspace.askRename(from: name, existing: app.workspaces), next != name {
                    app.renameWorkspace(from: name, to: next)
                }
            }))
        }

        // A tab's own menu, for the tab this page is in, with another tab beside it.
        if let window = page.textView?.window, let tabs = WindowTabs.models.object(forKey: window), tabs.tabs.count > 1 {
            let id = window.windowNumber
            rows.append(Row(id: "closeOtherTabs", symbol: "xmark.square", title: "Close Other Tabs", run: closing { tabs.closeOthers(id) }))
            rows.append(Row(id: "moveTab", symbol: "macwindow.badge.plus", title: "Move Tab to New Window", keywords: "detach",
                            run: closing { tabs.pullOut(id) }))
        }

        if page.kind == .markdown {
            rows.append(Row(id: "exportClean", symbol: "square.and.arrow.up", title: "Export as Markdown Without Comments…",
                            keywords: "strip remove clean", run: closing { page.exportMarkdownWithoutComments() }))
        }
        return rows
    }

    var templateCommands: [Row] {
        guard let folder = newFileFolder else { return [] }
        let page = page, workspace = workspace, place = "in " + placeName(folder)
        var rows = Templates.list(in: AppState.shared.templatesFolder).map { template in
            Row(id: "template " + template.url.path, symbol: "doc.badge.plus", title: template.name,
                detail: place, run: closing {
                guard let file = Workspace.newFile(in: folder, from: template.url) else { return }
                Palette.openCreated(file, in: folder, page: page, workspace: workspace)
            })
        }
        rows.append(Row(id: "templatesFolder", symbol: "folder", title: "Choose Templates Folder…", run: closing {
            if let picked = Templates.chooseFolder(startingAt: AppState.shared.templatesFolder) { AppState.shared.templatesFolder = picked }
        }))
        return rows
    }

    /// Where New File… makes its file: the open file's folder when the window's folders list it, else the first
    /// folder added. (The sidebar's goes by its highlighted row, which the palette doesn't have.)
    var newFileFolder: URL? {
        let space = workspace.wrappedValue
        if let parent = page.fileURL?.deletingLastPathComponent().realPath,
           !space.hidden.contains(where: { parent == $0.realPath || parent.hasPrefix($0.realPath + "/") }),
           let root = space.folders.first(where: { parent == $0.realPath || parent.hasPrefix($0.realPath + "/") }) {
            // Named from the folder as it was added, as the sidebar names its rows.
            return parent.dropFirst(root.realPath.count).split(separator: "/").reduce(root) { $0.appendingPathComponent(String($1), isDirectory: true) }
        }
        return space.folders.first
    }

    /// A folder as the sidebar shows it: its added folder's name, then the way down ("notes/drafts").
    private func placeName(_ folder: URL) -> String {
        guard let root = workspace.wrappedValue.folders.first(where: { folder.path == $0.path || folder.path.hasPrefix($0.path + "/") }) else {
            return (folder.path as NSString).abbreviatingWithTildeInPath
        }
        return root.lastPathComponent + folder.path.dropFirst(root.path.count)
    }

    /// What the sidebar does with a file it made: the folders on the way unfolded and listed again, then the file
    /// opened in this window, in this tab when it's a blank Untitled page and in Edit. Static: the palette is gone
    /// by the time the name dialog is answered.
    static func openCreated(_ file: URL, in folder: URL, page: PageController, workspace: Binding<Workspace>) {
        workspace.wrappedValue.unfold(from: folder, to: file.deletingLastPathComponent())
        FolderTrees.scanAll(containing: file)
        SidebarOpen.openNewFile(file, from: page.textView?.window, current: page.fileURL, hasText: page.hasText)
    }

    /// The sidebar's workspace menu picking another workspace: the window's tabs stay, its sidebar lists the other
    /// workspace, and folders not saved as a workspace are offered Save… first.
    static func switchWorkspace(to target: Workspace, page: PageController, workspace: Binding<Workspace>) {
        let current = workspace.wrappedValue
        guard current != target else { return }
        let tabs = page.textView?.window.flatMap { WindowTabs.models.object(forKey: $0) }
        if WorkspaceSwitch.needsPrompt(from: current, to: target) {
            switch WorkspaceSwitch.askUnsaved(switchingTo: target.name ?? "that workspace") {
            case .save:
                tabs?.saveWorkspaceThenSwitch?(target)
                return
            case .dontSave:
                break
            case .cancel:
                return
            }
        }
        // Through the window, which also clears the sidebar's search, as the sidebar's own switch does.
        if let move = tabs?.switchWorkspace { move(target) } else { workspace.wrappedValue = target }
    }
}
