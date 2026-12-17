import AppKit
import SwiftUI

enum OutlineSplit {
    static let key = "sidebarOutlineHeight"
    static let minimumList: CGFloat = 140
    static let minimumOutline: CGFloat = 120
    static let divider: CGFloat = 8
    static let folded: CGFloat = 44
    /// One Outline row and the gap under it.
    static let row: CGFloat = 26

    static func savedHeight() -> CGFloat {
        CGFloat(UserDefaults.hashbrown.object(forKey: key) as? Double ?? 240)
    }

    /// Where the divider may be dragged to: 120 points of Outline at least, 140 of file list.
    static func height(_ requested: CGFloat, in available: CGFloat) -> CGFloat {
        min(max(minimumOutline, requested), max(minimumOutline, available - minimumList - divider))
    }

    /// What the Outline is given, by what both hold (`list` and `outline`, their rows' full heights): the height it
    /// was dragged to, more where the file list's rows leave room, and never more than its headings take. A file
    /// list that fits beside the Outline's title keeps every row, so the Outline shrinks first, down to its title;
    /// a longer list scrolls anyway, and keeps 140 points. Whole rows, so the last one isn't cut in half.
    static func height(_ requested: CGFloat, in available: CGFloat, list: CGFloat, outline: CGFloat) -> CGFloat {
        let room = available - divider
        let keep = list <= room - folded ? list : min(list, minimumList)
        let wanted = max(requested, room - list, min(minimumOutline, outline))
        let shown = max(folded, min(wanted, outline, room - keep))
        return folded + ((shown - folded) / row).rounded(.down) * row
    }

    /// The Outline's full height for this many headings.
    static func outline(_ headings: Int) -> CGFloat { folded + CGFloat(headings) * row }
}

/// The file list's full height: its search field and every row it shows (`FolderList`).
struct FileListHeight: PreferenceKey {
    static let defaultValue: CGFloat = .infinity
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct DocumentSidebar: View {
    @Binding var workspace: Workspace
    @Binding var query: String
    var current: URL?
    var searchRequests: Int
    @ObservedObject var page: PageController
    @Binding var outlineHeight: CGFloat
    @Binding var outlineExpanded: Bool
    /// The window's tabs, when they're listed here and not in the top bar (View → Tabs in Sidebar).
    var tabs: WindowTabs?
    /// The From agents window's sidebar: the files agents sent, in place of the folders.
    var agents = false
    var onSaveWorkspace: ((Workspace?) -> Void)? = nil
    @State private var listHeight = FileListHeight.defaultValue

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                if let tabs { OpenTabs(tabs: tabs, theme: page.theme) }
                Group {
                    if agents {
                        AgentFilesList(page: page, current: current)
                    } else if let review = page.folderReview, workspace.folders.isEmpty, workspace.pinned.isEmpty {
                        FolderReviewFiles(review: review, page: page, current: current)
                    } else {
                        FolderSidebar(workspace: $workspace, query: $query, current: current, searchRequests: searchRequests,
                                      page: page, onSaveWorkspace: onSaveWorkspace)
                    }
                }
                    .environment(\.rowTint, Color(nsColor: page.theme.primary))
                    .frame(maxHeight: .infinity)
                    .onPreferenceChange(FileListHeight.self) { listHeight = $0 }
                if page.kind == .markdown && !page.headings.isEmpty {
                    // What the list of tabs leaves is the folders' and the Outline's to share: counted with it,
                    // the Outline left the folders two rows in a short window (seen on macOS 26.7).
                    let room = geometry.size.height - (tabs.map { OpenTabs.height($0.tabs.count) } ?? 0)
                    let visibleHeight = outlineExpanded
                        ? OutlineSplit.height(outlineHeight, in: room, list: listHeight, outline: OutlineSplit.outline(page.headings.count))
                        : OutlineSplit.folded
                    if outlineExpanded {
                        OutlineResizeDivider(height: $outlineHeight, shown: visibleHeight, available: room)
                            .frame(height: OutlineSplit.divider)
                    } else { Divider() }
                    SidebarOutline(page: page, expanded: $outlineExpanded, height: visibleHeight)
                        .frame(height: visibleHeight)
                }
            }
        }
        .onChange(of: outlineHeight) { _, height in
            UserDefaults.hashbrown.set(Double(height), forKey: OutlineSplit.key)
        }
    }
}

private struct OutlineResizeDivider: NSViewRepresentable {
    @Binding var height: CGFloat
    /// The height it's drawn at, which a drag starts from.
    let shown: CGFloat
    let available: CGFloat

    func makeNSView(context: Context) -> OutlineResizeView { OutlineResizeView() }

    func updateNSView(_ view: OutlineResizeView, context: Context) {
        view.height = shown
        view.available = available
        view.resize = { height = OutlineSplit.height($0, in: available) }
        view.needsDisplay = true
    }
}

final class OutlineResizeView: NSView {
    var height: CGFloat = 240
    var available: CGFloat = 640
    var resize: ((CGFloat) -> Void)?
    private var dragOrigin: CGFloat?
    private var dragHeight: CGFloat = 240
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.midY, width: bounds.width, height: 1).fill()
        NSColor.secondaryLabelColor.withAlphaComponent(0.5).setFill()
        NSBezierPath(roundedRect: NSRect(x: bounds.midX - 14, y: bounds.midY - 1, width: 28, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
    }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeUpDown) }
    // In the window's coordinates, which run upwards: this view moves as the Outline grows, so measuring the mouse
    // against it made every other event undo the one before (the owner: "extremely jittery").
    override func mouseDown(with event: NSEvent) {
        dragOrigin = event.locationInWindow.y
        dragHeight = height
    }
    override func mouseDragged(with event: NSEvent) {
        guard let dragOrigin else { return }
        resize?(dragHeight + event.locationInWindow.y - dragOrigin)
    }
    override func mouseUp(with event: NSEvent) { dragOrigin = nil }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityLabel() -> String? { "Resize Outline" }
    override func accessibilityValue() -> Any? { Int(height) }
    override func accessibilityMinValue() -> Any? { Int(OutlineSplit.minimumOutline) }
    override func accessibilityMaxValue() -> Any? { Int(max(OutlineSplit.minimumOutline, available - OutlineSplit.minimumList - OutlineSplit.divider)) }
    override func accessibilityPerformIncrement() -> Bool { resize?(height + 20); return true }
    override func accessibilityPerformDecrement() -> Bool { resize?(height - 20); return true }
}

struct SidebarOutline: View {
    @ObservedObject var page: PageController
    @Binding var expanded: Bool
    var height: CGFloat

    init(page: PageController, expanded: Binding<Bool> = .constant(true), height: CGFloat = 240) {
        self.page = page
        self._expanded = expanded
        self.height = height
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(page.headings) { heading in
                            Button { page.jumpToHeading(heading.id) } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "circle.fill")
                                        .font(.system(size: 6))
                                        .opacity(page.currentHeading == heading.id ? 1 : 0)
                                        .accessibilityHidden(true)
                                    Text(heading.title).lineLimit(1)
                                }
                                .padding(.leading, CGFloat(max(0, heading.level - 1)) * 12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 4)
                            .help(heading.title)
                            .accessibilityLabel("\(heading.title), heading \(heading.level)")
                            .accessibilityValue(page.currentHeading == heading.id ? "Current heading" : "")
                            .id(heading.id)
                        }
                    }
                }
                .onAppear { if let id = page.currentHeading { proxy.scrollTo(id, anchor: .center) } }
                .onChange(of: page.currentHeading) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
                .onChange(of: expanded) { _, open in
                    if open, let id = page.currentHeading { proxy.scrollTo(id, anchor: .center) }
                }
            }
            .frame(height: max(0, height - OutlineSplit.folded))
        } label: {
            Label("Outline", systemImage: "list.bullet.indent")
                .font(.subheadline.weight(.semibold))
        }
        .padding(12)
    }
}
