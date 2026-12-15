import AppKit

extension AppChecks {
    /// A picture is sized by its corner or its menu, in its own proportions. The size is that one picture's, comes
    /// back when the page is loaded again, and leaves the Markdown alone.
    static func checkImageSizes() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hashbrown-sizes-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let tall = folder.appendingPathComponent("tall.png")
        let file = folder.appendingPathComponent("check.md")
        let text = "![One](tall.png)\n\nWords.\n\n![Two](tall.png)\n\n> ![Quoted](tall.png)\n"
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 400, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let png = bitmap.representation(using: .png, properties: [:]),
              (try? png.write(to: tall)) != nil, (try? Data(text.utf8).write(to: file)) != nil else {
            return expect(false, "a portrait picture can be made to size")
        }

        /// The page's pictures, laid out and drawn, so each is in its place.
        func pictures(of page: Page) -> [ImageBlockView] {
            finishQueuedWork()
            if let container = page.view.textContainer { page.view.layoutManager?.ensureLayout(for: container) }
            if let drawn = page.view.bitmapImageRepForCachingDisplay(in: page.view.bounds) { page.view.cacheDisplay(in: page.view.bounds, to: drawn) }
            return page.controller.widgets.liveViews.compactMap { $0 as? ImageBlockView }
        }
        func sizes(of page: Page) -> [NSSize] {
            pictures(of: page).map { NSSize(width: $0.picture.width.rounded(), height: $0.picture.height.rounded()) }
        }

        let page = Page("")
        let window = NSWindow(contentRect: NSRect(x: -10000, y: 0, width: 800, height: 2000), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = page.view
        defer { window.contentView = nil; window.close() }
        page.controller.load(text: text, filename: "check.md", url: file)
        func mouse(_ type: NSEvent.EventType, _ point: NSPoint) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }

        let whole = NSSize(width: 300, height: 400)
        let half = NSSize(width: 150, height: 200)
        let before = sizes(of: page)
        expect(before == [whole, whole, whole], "pictures start at their own size, one in a quote too", "\(before)")
        guard before.count == 3 else { return }

        let second = pictures(of: page)[1]
        let corner = second.convert(NSPoint(x: second.picture.width - 8, y: 8), to: nil)
        guard let down = mouse(.leftMouseDown, corner), let up = mouse(.leftMouseUp, corner),
              let pulled = mouse(.leftMouseDragged, NSPoint(x: corner.x - 150, y: corner.y + 200)),
              let released = mouse(.leftMouseUp, NSPoint(x: corner.x - 150, y: corner.y + 200)) else {
            return expect(false, "the offscreen window can send a corner drag")
        }
        second.mouseDown(with: down)
        second.mouseUp(with: up)
        finishQueuedWork()
        expect(page.controller.pageOptions.imageWidths.isEmpty, "a click on a picture's corner keeps no size", "\(page.controller.pageOptions.imageWidths)")

        second.mouseDown(with: down)
        second.mouseDragged(with: pulled)
        expect(second.picture == half && second.fittingHeight == 200 && page.controller.pageOptions.imageWidths.isEmpty,
               "a drag shows the size in proportion as it goes, and keeps nothing yet", "\(second.picture) \(page.controller.pageOptions.imageWidths)")
        second.mouseUp(with: released)
        let after = sizes(of: page)
        expect(after == [whole, half, whole], "let go, that picture alone has the new size, though all three are one file", "\(after)")
        let kept = page.controller.pageOptions.imageWidths
        expect(kept.count == 1 && abs((kept.values.first ?? 0) - Double(150 / page.controller.zoom)) < 0.01, "one width is kept, in points before zoom", "\(kept)")
        expect(page.controller.rawText == text && page.saved.isEmpty, "and the Markdown isn't touched", page.controller.rawText)
        let copies = Page("")
        copies.controller.load(text: text, filename: nil, url: folder.appendingPathComponent("copies.md"))
        let oldPictures = pictures(of: copies)
        if oldPictures.count == 3 {
            oldPictures[1].onSize?(Double(150 / copies.controller.zoom))
            copies.controller.sourceEdited("![Zero](tall.png)\n\n" + text)
            RunLoop.main.run(until: Date().addingTimeInterval(0.45))
            let duplicateSizes = sizes(of: copies)
            expect(duplicateSizes == [whole, whole, half, whole], "an earlier copy does not take another picture's width", "\(duplicateSizes)")
        } else { expect(false, "three pictures before inserting a fourth") }

        // Another page in between, so the size comes back from where it's stored. Every block has a new id after a
        // load; the words around a picture and its alt text may have changed too.
        page.controller.load(text: "", filename: nil, url: nil)
        expect(page.controller.pageOptions.imageWidths.isEmpty, "another page in the same tab starts with no sizes")
        page.controller.load(text: "New first line.\n\n" + text.replacingOccurrences(of: "Two", with: "Reworded"), filename: "check.md", url: file)
        let reloaded = sizes(of: page)
        expect(reloaded == [whole, half, whole], "the size is there when the file is opened again", "\(reloaded)")

        // The menu, from a right-click on the page where the picture is.
        let frame = reloaded.count == 3 ? pictures(of: page)[1].frame : .zero
        if let blank = mouse(.rightMouseDown, page.view.convert(NSPoint(x: frame.minX + 230, y: frame.midY), to: nil)) {
            expect(page.view.menu(for: blank)?.items.first?.title != "Image Size", "blank space beside a picture has no size command")
        }
        if let click = mouse(.rightMouseDown, page.view.convert(NSPoint(x: frame.minX + 20, y: frame.midY), to: nil)),
           let first = page.view.menu(for: click)?.items.first, let menu = first.submenu {
            let titles = menu.items.map(\.title)
            let ticked = menu.items.filter { $0.state == .on }.map(\.title)
            expect(first.title == "Image Size" && titles == ["Automatic Size", "75%", "50%", "25%"] && ticked == ["50%"],
                   "a right-click on a picture offers its sizes, the one it has ticked", "\(first.title) \(titles) \(ticked)")
            menu.performActionForItem(at: 0)
            let reset = sizes(of: page)
            expect(reset == [whole, whole, whole] && page.controller.pageOptions.imageWidths.isEmpty,
                   "Automatic Size puts it back and keeps nothing", "\(reset) \(page.controller.pageOptions.imageWidths)")
        } else {
            expect(false, "a right-click on a picture has an Image Size menu")
        }

        // A picture added to a page that isn't saved yet.
        let untitled = Page("Words.\n")
        untitled.controller.insertImages([tall])
        let inserted = untitled.saved
        pictures(of: untitled).last?.onSize?(Double(150 / untitled.controller.zoom))
        let added = sizes(of: untitled)
        expect(added == [half] && untitled.saved == inserted, "a picture just added to an untitled page can be sized", "\(added) \(untitled.saved)")

        // The bounds: zoom counts, but never past the picture's own size or the column.
        let alone = ImageBlockView(alt: "", url: "tall.png", baseURL: tall.deletingLastPathComponent(), theme: .paper, zoom: 2)
        func width(chosen: Double?, column: CGFloat) -> CGFloat {
            alone.chosenWidth = { chosen }
            alone.layout(width: column)
            return alone.picture.width
        }
        let bounds = [width(chosen: 100, column: 1000), width(chosen: 900, column: 1000), width(chosen: 900, column: 200), width(chosen: 1, column: 1000)]
        expect(bounds == [200, 300, 200, 48], "a kept width follows the zoom, up to the picture's own size and the column's", "\(bounds)")
        let tiny = width(chosen: nil, column: 40)
        expect(tiny == 40 && alone.grip == nil && alone.sizeMenu == nil, "a picture with no room to be smaller has no corner and no menu", "\(tiny)")

        let bannerURL = folder.appendingPathComponent("banner.png")
        guard let bannerPNG = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 30, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                bytesPerRow: 0, bitsPerPixel: 0)?.representation(using: .png, properties: [:]),
              (try? bannerPNG.write(to: bannerURL)) != nil else { return expect(false, "create a thin banner") }
        let banner = ImageBlockView(alt: "", url: "banner.png", baseURL: bannerURL.deletingLastPathComponent(), theme: .paper, zoom: 1)
        banner.chosenWidth = { 75 }
        banner.layout(width: 300)
        guard let grip = banner.grip else { return expect(false, "a thin banner has a resize handle") }
        expect(banner.picture.height < grip.midY && banner.bounds.contains(grip) &&
               banner.containsPicture(NSPoint(x: grip.midX, y: grip.midY)), "the handle stays reachable above a thin banner")
    }
}
