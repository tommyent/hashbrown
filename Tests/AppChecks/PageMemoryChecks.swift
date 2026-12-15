#if APP_CHECKS
import AppKit

extension AppChecks {
    static func checkPageMemory() {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent("notes.md")
        let other = folder.appendingPathComponent("other/notes.md")
        let first = "# Notes\n\nOne.\n\nTwo.\n"
        let second = first.replacingOccurrences(of: "One.", with: "One more.")
        let third = second + "\nThree.\n"
        func settle(_ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(5)
            while !condition(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        }
        do {
            try fm.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(first.utf8).write(to: file)
            try Data(first.utf8).write(to: other)
            let page = Page("")
            let c = page.controller
            c.updatePageOptions { $0.imageWidths["portrait"] = 160 }
            c.load(text: first, filename: nil, url: file, carryingOptions: true)
            c.updatePageOptions { $0.fontFamily = "Georgia" }
            let store = PageMemory(file)
            expect(store.options() == PageOptions(fontFamily: "Georgia", imageWidths: ["portrait": 160]),
                   "the first save keeps a picture width, then a font choice keeps both")
            expect((try? Data(contentsOf: file)) == Data(first.utf8), "display options leave the file untouched")
            settle { c.canCompare }
            expect(!c.tracked && c.localHistory?.reference?.text == first && c.changeCount == 0, "a page outside Git starts with its own text")
            var previous = first
            for next in [second, third] {
                try Data(next.utf8).write(to: file, options: .atomic)
                c.load(text: next, filename: nil, url: file)
                c.reloadedFromDisk(previous: previous)
                previous = next
            }
            settle { c.changeCount == 2 }
            c.toggleChangesView()
            expect(!c.showDiff && c.showHistory && c.headText == first && c.changeCount == 2 && c.reloadNotice == 1,
                   "Compare includes both outside writes, the notice only the most recent")
            let diskHistory = try store.history()
            expect(diskHistory.versions.map(\.text) == [third, second, first], "the three versions are kept in order")
            c.selectLocal(diskHistory.versions.dropFirst().first?.id)
            c.toggleDiff()
            expect(c.showDiff && c.headText == second && c.changeCount == 1, "Compare uses the selected local version")
            c.load(text: first, filename: nil, url: other)
            settle { c.canCompare }
            expect(!c.showDiff && c.pageOptions == PageOptions() && c.localHistory?.versions.count == 1,
                   "the same filename in another folder shares neither comparison nor appearance")
            let reopened = Page("")
            let next = reopened.controller
            next.load(text: third, filename: nil, url: file)
            settle { next.changeCount == 2 }
            expect(next.headText == first && next.pageOptions == store.options(), "reopening restores the comparison and both display choices")
            next.markReviewed()
            expect(next.changeCount == 0 && (try? store.history().reference?.text) == third, "review advances the saved comparison")
            reopened.type(" extra", after: "Three")
            settle { next.changeCount == 1 }
            next.markReviewed()
            expect(next.changeCount == 1 && (try? store.history().reference?.text) == third, "an unsaved edit is marked and cannot replace the comparison")
            try Data(reopened.saved.utf8).write(to: file, options: .atomic)
            next.confirmedSave(reopened.saved)
            let history = try store.history()
            expect(next.changeCount == 1 && history.reference?.text == third && history.versions.first?.text == reopened.saved,
                   "saving records a new version and preserves the reviewed text")
            next.toggleHistory()
            if let oldest = history.versions.last {
                next.selectLocal(oldest.id)
                next.restoreVersion(oldest.id)
                expect(reopened.saved == first && next.headText == third, "restore edits the page and preserves the review point")
            }
            next.resetHistory(enabled: false)
            let disabled = try store.history()
            expect(!disabled.enabled && disabled.versions.isEmpty && store.options() == next.pageOptions,
                   "disabling removes stored copies and keeps display choices")
            var capped = history
            for i in 1...50 { capped.record(.init("Version \(i)", .saved)) }
            expect(capped.versions.count == 30 && capped.reference?.text == third && capped.versions.first?.text == "Version 50",
                   "the 30-version limit retains the review point")
            expect(capped.versions.contains { $0.text == first }, "a burst of saves keeps earlier versions available")
            let renamed = folder.appendingPathComponent("renamed.md")
            try fm.moveItem(at: file, to: renamed)
            next.load(text: third, filename: nil, url: renamed, carryingOptions: true)
            settle { next.localHistory != nil }
            expect(store.options() == PageOptions() && PageMemory(renamed).options().fontFamily == "Georgia",
                   "renaming moves settings away from the old name")
            expect(next.localHistory?.enabled == false, "renaming a file keeps recording disabled")
            let back = Page("")
            back.controller.load(text: first, filename: nil, url: file)
            settle { back.controller.localHistory != nil }
            expect(back.controller.localHistory?.enabled == true, "a new page at the old path starts fresh")
        } catch { expect(false, "page memory fixture", String(describing: error)) }
    }
}
#endif
