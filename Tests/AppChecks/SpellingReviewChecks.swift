import AppKit
import SwiftUI

extension AppChecks {
    static func checkSpellingReview() {
        let source = "Please **recieve** this. Please recieve that.\n\n`recieve` and $recieve$ and [link](recieve).\n\n<kbd>recieve</kbd> now.\n"
        let page = Page(source)
        let window = NSWindow(contentRect: page.view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = page.view
        defer { window.contentView = nil }
        let controller = page.controller
        controller.setEditing(false)
        let palette = Palette(page: controller, workspace: .constant(Workspace()))
        palette.query = "Review Spelling"
        palette.submit()
        expect(controller.editing && controller.showSpellingReview, "the palette opens spelling review from reading mode")
        let review = SpellingReview(page: controller)
        func scan() {
            var done = false
            let work = Task { await review.scan(); done = true }
            let stop = Date().addingTimeInterval(5)
            while !done && Date() < stop { RunLoop.main.run(until: Date().addingTimeInterval(0.025)) }
            if !done { work.cancel() }
            expect(done && !review.checking && !review.unavailable, "the spelling service returned a usable result")
        }
        scan()
        let words = review.hits.filter { $0.word == "recieve" }
        expect(words.count == 2, "spelling review skips code, math, link targets and keyboard tags", "\(review.hits)")
        guard words.count == 2 else { return }
        review.reveal(words[0])
        expect(page.view.selectedRange() == words[0].range, "selecting a suggestion highlights its occurrence")
        review.dismiss(words[1])
        expect(review.hits.contains(words[0]) && !review.hits.contains(words[1]) && page.saved.isEmpty,
               "dismiss leaves the other occurrence and Markdown alone")
        let undo = page.view.undoManager
        undo?.groupsByEvent = false
        undo?.beginUndoGrouping()
        review.accept("receive", for: words[0])
        undo?.endUndoGrouping()
        expectSaved(page, source.replacingOccurrences(of: "**recieve**", with: "**receive**"),
                    "a correction keeps bold and does not rewrite another occurrence")
        undo?.undo()
        expectSaved(page, source, "one Undo restores the original Markdown after a correction")
        undo?.beginUndoGrouping()
        page.type(" also", after: "Please")
        undo?.endUndoGrouping()
        let before = page.saved
        review.accept("receive", for: words[0])
        expect(page.saved == before, "an old suggestion cannot replace newly typed text")
        scan()
        expect(review.hits.filter { $0.word == "recieve" }.count == 1,
               "a dismissed occurrence stays dismissed after typing earlier in the paragraph")
        controller.toggleSource()
        expect(!controller.showSpellingReview && controller.showSource, "the Markdown pane takes the place of spelling")
        controller.toggleSpellingReview()
        expect(controller.showSpellingReview && !controller.showSource, "spelling takes the place of the Markdown pane")
        controller.setEditing(false)
        expect(!controller.showSpellingReview, "leaving Edit closes spelling review")
        controller.load(text: "{}", filename: "sample.json", url: nil)
        controller.toggleSpellingReview()
        expect(!controller.showSpellingReview && !controller.canReviewSpelling, "read-only JSON has no spelling review")
    }
}
