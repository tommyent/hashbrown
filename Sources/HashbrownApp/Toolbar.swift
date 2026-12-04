import AppKit
import SwiftUI

/// One zoom button, its level in a popover. Dimmed at 100%, where there's nothing to undo; VoiceOver reads the
/// level as its value.
struct ZoomButton: View {
    @ObservedObject var page: PageController
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            Label("Zoom", systemImage: "plus.magnifyingglass")
                .foregroundStyle(page.zoomPercent == 100 ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
        }
        .help("Zoom: \(page.zoomPercent)%")
        .accessibilityValue("\(page.zoomPercent) percent")
        .popover(isPresented: $open, arrowEdge: .bottom) { ZoomPopover(page: page) }
    }
}

/// The level, − and +, and Actual Size, with their keys. Not private: the checks draw it.
struct ZoomPopover: View {
    @ObservedObject var page: PageController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Zoom").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("\(page.zoomPercent)%").font(.system(size: 20, weight: .semibold).monospacedDigit())
                    .accessibilityLabel("Zoom level \(page.zoomPercent) percent")
            }
            HStack(spacing: 8) {
                Button { page.zoom(by: 1 / 1.1, anchor: nil) } label: {
                    Label("Zoom Out", systemImage: "minus").labelStyle(.iconOnly).frame(width: 24, height: 17)
                }
                .disabled(page.zoom <= PageController.zoomLimits.lowerBound + 0.01)
                Button { page.zoom(by: 1.1, anchor: nil) } label: {
                    Label("Zoom In", systemImage: "plus").labelStyle(.iconOnly).frame(width: 24, height: 17)
                }
                .disabled(page.zoom >= PageController.zoomLimits.upperBound - 0.01)
                Button("Actual Size") { page.zoomReset() }
                    .disabled(page.zoomPercent == 100)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            Text("⌘−   ⌘+   ⌘0 actual size").font(.system(size: 11)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(14)
        .frame(width: 236)
        .tint(Color(nsColor: page.theme.accent))
    }
}

/// Edit, Markdown Beside the Page and Changes in one capsule. AppKit buttons in one AppKit view, because a
/// second SwiftUI control in a toolbar item is read out with the first one's name (see `InfoButton`), and an
/// AppKit button's name is its own. Whatever is on is filled with the theme's primary.
final class ViewPill: NSView {
    struct Shown: Equatable {
        var editing = false
        /// Why the page can't be edited, shown in Edit's place.
        var readOnly: String?
        var source = false
        var sourceAllowed = true
        var changes = false
        var changeCount = 0
        var tracked = false
        var fill: NSColor = .controlAccentColor
        var ink: NSColor = .white
    }

    let edit = PillButton(), source = PillButton(), changes = PillButton()
    var onEdit: () -> Void = {}
    var onSource: () -> Void = {}
    var onChanges: () -> Void = {}
    private(set) var shown = Shown()
    private let explaining = NSPopover()
    /// The height of the system's toolbar capsules, as the spot's (`SupporterPill`).
    static let height: CGFloat = 36

    init() {
        super.init(frame: .zero)
        for (button, action) in [(edit, #selector(editPressed)), (source, #selector(sourcePressed)), (changes, #selector(changesPressed))] {
            button.target = self
            button.action = action
            addSubview(button)
        }
        explaining.behavior = .transient
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Views")
        show(Shown())
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func show(_ next: Shown) {
        shown = next
        if let reason = next.readOnly {
            edit.show(symbol: "lock", title: nil, name: "Read Only", lit: false, next)
            edit.toolTip = reason
            edit.setAccessibilityHelp(reason)
        } else {
            edit.show(symbol: "pencil", title: nil, name: "Edit", lit: next.editing, next)
            edit.toolTip = next.editing ? "Stop editing (⌘E)" : "Edit this page (⌘E)"
            // Set, not cleared: a nil help hid the tooltip from VoiceOver too.
            edit.setAccessibilityHelp(edit.toolTip)
        }
        source.isEnabled = next.sourceAllowed
        source.show(symbol: "rectangle.split.2x1", title: nil, name: "Markdown Beside the Page", lit: next.source, next)
        source.toolTip = "Show the Markdown beside the page (⌘R)"
        changes.isEnabled = next.tracked
        // The count shows only when there is one.
        changes.show(symbol: "plusminus", title: next.changeCount == 0 ? nil : "\(next.changeCount)",
                     name: next.changeCount == 0 ? "Changes" : "\(next.changeCount) Changed", lit: next.changes, next)
        changes.toolTip = next.tracked ? "Show version history" : "This file has no committed version to compare with"
        invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private var buttons: [PillButton] { [edit, source, changes] }

    override var intrinsicContentSize: NSSize {
        NSSize(width: buttons.reduce(4) { $0 + $1.width }, height: Self.height)
    }

    override func layout() {
        super.layout()
        var x: CGFloat = 2
        for button in buttons {
            button.frame = NSRect(x: x, y: 2, width: button.width, height: Self.height - 4)
            x += button.width
        }
    }

    // A toggle button turns itself on or off as it's clicked; it shows what the page says, once the page says it.
    @objc private func editPressed() {
        edit.state = edit.lit ? .on : .off
        guard let reason = shown.readOnly else { return onEdit() }
        // Where Edit would be, a button that says why it isn't.
        let label = NSTextField(wrappingLabelWithString: reason + ".")
        label.preferredMaxLayoutWidth = 260
        let holder = NSViewController()
        holder.view = NSView(frame: NSRect(x: 0, y: 0, width: 288, height: label.fittingSize.height + 28))
        label.frame = holder.view.bounds.insetBy(dx: 14, dy: 14)
        holder.view.addSubview(label)
        explaining.contentViewController = holder
        explaining.show(relativeTo: edit.bounds, of: edit, preferredEdge: .minY)
    }

    @objc private func sourcePressed() {
        source.state = source.lit ? .on : .off
        onSource()
    }

    @objc private func changesPressed() {
        changes.state = changes.lit ? .on : .off
        onChanges()
    }
}

/// One of the pill's buttons: a symbol and perhaps a count, on the theme's primary while it's on.
final class PillButton: NSButton {
    private(set) var lit = false

    init() {
        super.init(frame: .zero)
        isBordered = false
        imageHugsTitle = true
        setButtonType(.toggle)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    var width: CGFloat { title.isEmpty ? 38 : ceil(attributedTitle.size().width) + 44 }

    /// The bar's own black or white, whatever look the glass gives the view.
    static let ink = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 1, alpha: 0.9) : NSColor(white: 0, alpha: 0.85)
    }

    func show(symbol: String, title: String?, name: String, lit: Bool, _ shown: ViewPill.Shown) {
        self.lit = lit
        // The theme's ink on its primary: the system's white read at 2.0 to 2.5:1 there in dark themes.
        let ink: NSColor = lit ? shown.ink : (isEnabled ? Self.ink : Self.ink.withAlphaComponent(0.3))
        // In its own colour, not a template, and not the system's label colour: in the toolbar's glass both came
        // out the grey of a dimmed control (seen on m1), and the pill looked switched off beside the zoom button.
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: name)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .regular).applying(.init(paletteColors: [ink])))
        contentTintColor = ink
        imagePosition = title == nil ? .imageOnly : .imageLeading
        attributedTitle = NSAttributedString(string: title ?? "", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: ink])
        state = lit ? .on : .off
        setAccessibilityLabel(name)
        layer?.backgroundColor = lit ? shown.fill.cgColor : nil
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }
}

/// The pill in the toolbar, kept to the page's state.
struct ViewPillItem: NSViewRepresentable {
    @ObservedObject var page: PageController

    func makeNSView(context: Context) -> ViewPill { ViewPill() }

    func updateNSView(_ pill: ViewPill, context: Context) {
        let page = page
        pill.onEdit = { page.setEditing(!page.editing) }
        pill.onSource = { page.toggleSource() }
        pill.onChanges = { page.toggleChangesView() }
        let next = ViewPill.Shown(page)
        if next != pill.shown { pill.show(next) }
    }
}

extension ViewPill.Shown {
    @MainActor init(_ page: PageController) {
        self.init(editing: page.editing, readOnly: page.readOnlyReason, source: page.showSource, sourceAllowed: page.kind == .markdown,
                  changes: page.showingChanges, changeCount: page.changeCount, tracked: page.tracked,
                  fill: page.theme.primary, ink: page.theme.accentInk)
    }
}
