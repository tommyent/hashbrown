#if APP_CHECKS
import AppKit
import SwiftUI

extension AppChecks {
    static func checkFolderReview() {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: FolderScan.real(fm.homeDirectoryForCurrentUser), isDirectory: true)
        let root = home.appendingPathComponent("Reports", isDirectory: true)
        let alias = home.appendingPathComponent("Reports alias", isDirectory: true)
        let hidden = root.appendingPathComponent("Hidden", isDirectory: true)
        let first = root.appendingPathComponent("Note 2.md")
        let last = root.appendingPathComponent("Note 10.md")
        let source = "# Draft\n"
        func wait(_ done: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !done(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        do {
            try fm.createDirectory(at: hidden, withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: alias, withDestinationURL: root)
            for file in [first, last, hidden.appendingPathComponent("Skip.md"), root.appendingPathComponent("Skip.json")] {
                try Data(source.utf8).write(to: file)
            }
            var space = Workspace()
            space.hidden = [hidden]
            let page = Page("")
            let opened = alias.appendingPathComponent(first.lastPathComponent)
            page.controller.load(text: source, filename: first.lastPathComponent, url: opened)
            let palette = Palette(page: page.controller, workspace: .constant(space))
            guard let row = palette.rows.first(where: { $0.id == "reviewFolder" }) else {
                return expect(false, "Review This Folder is in the command palette")
            }
            row.run()
            guard let review = page.controller.folderReview else { return expect(false, "the palette starts folder review") }
            wait { review.loaded }
            expect(review.files == [first, last] && review.reviewed.isEmpty,
                   "folder review follows the sidebar's order and ignores hidden folders and non-Markdown files")
            expect(review.listed(opened) == first && review.listed(first.resolvingSymlinksInPath()) == first &&
                   review.adjacent(to: opened, by: 1) == last && review.adjacent(to: opened, by: -1) == nil,
                   "the open note matches its scanned row through a folder alias and the next arrow leaves it")
            var visits = [URL]()
            page.controller.openFile = { [weak controller = page.controller] url, _, _ in
                visits.append(url)
                controller?.fileURL = url
            }
            let step = page.controller.stepInFolderReview
            step(1)
            step(1)
            step(-1)
            expect(visits == [last, first], "a reused review shortcut follows the current page and stops at the end")
            expect(review.adjacent(to: first, by: -1) == nil && review.adjacent(to: first, by: 1) == last &&
                   review.adjacent(to: last, by: -1) == first && review.adjacent(to: last, by: 1) == nil,
                   "previous and next stop at the ends")
            func toggle(_ text: String) {
                var done = false
                Task { await review.toggle(opened, text: text); done = true }
                wait { done }
            }
            toggle("Unsaved")
            expect(review.reviewed.isEmpty && review.message != nil, "folder review never marks a version the reader hasn't seen")
            toggle(source)
            expect(review.reviewed == [first] && review.adjacent(to: nil, by: 1) == last, "resume skips reviewed files")
            let reopened = FolderReview(root, hidden: [hidden])
            wait { reopened.loaded }
            expect(reopened.reviewed == [first] && (try? Data(contentsOf: first)) == Data(source.utf8) && page.saved.isEmpty,
                   "folder progress survives reopening without an edit or a write to the note")
            toggle(source)
            expect(review.reviewed.isEmpty, "a review mark can be undone")
            toggle(source)
            try Data("Changed\n".utf8).write(to: first, options: .atomic)
            try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: first.path)
            review.refresh()
            wait { review.reviewed.isEmpty }
            expect(review.reviewed.isEmpty, "changing a reviewed file puts it back in the queue")
        } catch {
            expect(false, "the review fixture can be created", error.localizedDescription)
        }
    }
}
#endif
