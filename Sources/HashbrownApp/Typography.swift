import SwiftUI

struct Typography: Codable, Equatable {
    var interface = ""
    var text = ""
    var mono = ""
    var size: CGFloat = 16
    var spacing: CGFloat = 5
    var readingWidth: CGFloat = 700
    var editingWidth: CGFloat = 700
    var leftAligned = false
    var lineNumbers = Numbers.off
    var covers = Covers.hidden
    var colorHeadings = false
    var indentSections = false
    var indentWidth = 3
    var headings = Array(repeating: Heading(), count: 6)

    enum Numbers: String, Codable, CaseIterable { case off, absolute, relative }
    enum Covers: String, Codable, CaseIterable { case hidden = "Hidden", scroll = "Scroll with page", pinned = "Pinned" }
    enum Ink: String, Codable, CaseIterable { case automatic, text, accent, link, keyword, string, number, type, muted }
    struct Heading: Codable, Equatable {
        var family = ""
        var ink = Ink.automatic
    }

    static func load(from defaults: UserDefaults) -> Self {
        guard let data = defaults.data(forKey: "typography"), let value = try? JSONDecoder().decode(Self.self, from: data),
              value.headings.count == 6, (11...28).contains(value.size), (0...16).contains(value.spacing),
              (360...1600).contains(value.readingWidth), (360...1600).contains(value.editingWidth),
              (1...8).contains(value.indentWidth) else { return Self() }
        return value
    }

    @MainActor static var current: Self { AppState.shared.typography }
    /// Scoped to the synchronous draw of the page trying a font.
    @TaskLocal static var preview: Typography?
    @MainActor static func body(_ zoom: CGFloat) -> CGFloat { current.size * zoom }
    @MainActor static func code(_ zoom: CGFloat) -> CGFloat { HBMetrics.code(zoom * current.size / 16) }
    @MainActor static func heading(_ level: Int, zoom: CGFloat) -> CGFloat { HBMetrics.heading(level, zoom: zoom * current.size / 16) }

    func color(_ level: Int, theme: HBTheme) -> NSColor {
        guard (1...6).contains(level) else { return theme.ink }
        var ink = headings[level - 1].ink
        if ink == .automatic && colorHeadings { ink = [.accent, .keyword, .string, .number, .type, .link][level - 1] }
        switch ink {
        case .automatic: return level == 6 ? theme.muted : theme.ink
        case .text: return theme.ink
        case .accent: return theme.accent
        case .link: return theme.link
        case .keyword: return theme.keyword
        case .string: return theme.stringColor
        case .number: return theme.numberColor
        case .type: return theme.typeColor
        case .muted: return theme.muted
        }
    }

    /// Text on a page passes the page's theme, which has the file's own font. A heading's font and the code font
    /// set in Settings come before it.
    @MainActor static func font(_ size: CGFloat, level: Int = 0, bold: Bool = false, italic: Bool = false,
                                code: Bool = false, list: Bool = false, theme: HBTheme? = nil) -> NSFont {
        let style = preview ?? current
        var family = theme?.textFamily ?? style.text
        if (1...6).contains(level), !style.headings[level - 1].family.isEmpty { family = style.headings[level - 1].family }
        if code { family = style.mono }
        let manager = NSFontManager.shared
        // The bridge reads these traits back as Markdown. A missing italic face must never erase emphasis.
        var traits: NSFontTraitMask = bold ? .boldFontMask : []
        if italic { traits.insert(.italicFontMask) }
        if !family.isEmpty, let face = manager.font(withFamily: family, traits: traits, weight: bold ? 9 : 5, size: size),
           manager.traits(of: face).intersection([.boldFontMask, .italicFontMask]) == traits { return face }
        let weight: NSFont.Weight = bold ? .semibold : .regular
        let face = code ? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
            : list ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        return italic ? manager.convert(face, toHaveTrait: .italicFontMask) : face
    }

    func interfaceFont(weight: Font.Weight = .regular) -> Font {
        (interface.isEmpty ? Font.system(size: 13) : Font.custom(interface, fixedSize: 13)).weight(weight)
    }
}

/// Indent the available line, leaving the attributed text and the bridge's saved runs untouched.
final class PageColumn: NSTextContainer {
    private var sections: [(start: Int, inset: CGFloat)] = []

    // TextKit can wrap the inserted text before textDidChange rebuilds the outline.
    func shiftSections(after range: NSRange, added: Int) {
        let delta = added - range.length
        guard delta != 0 else { return }
        for i in sections.indices where sections[i].start > range.location {
            sections[i].start = max(range.location, sections[i].start + delta)
        }
    }

    @MainActor func indent(_ page: PageController, enabled: Bool) {
        guard enabled || !sections.isEmpty else { return }
        var next: [(start: Int, inset: CGFloat)] = []
        if enabled {
            let levels = Dictionary(page.headings.map { ($0.id.uuidString, $0.level) }, uniquingKeysWith: { first, _ in first })
            let space = (" " as NSString).size(withAttributes: [.font: Typography.font(Typography.body(page.zoom), theme: page.theme)]).width
            for entry in page.shown.order {
                if let level = levels[entry.id] {
                    next.append((entry.range.location, space * CGFloat((level - 1) * Typography.current.indentWidth)))
                }
            }
        }
        let changed = !sections.elementsEqual(next, by: ==)
        sections = next
        if changed { layoutManager?.textContainerChangedGeometry(self) }
    }

    func sectionInset(at index: Int) -> CGFloat {
        var low = 0, high = sections.count
        while low < high {
            let mid = (low + high) / 2
            if sections[mid].start <= index { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? 0 : min(sections[low - 1].inset, max(0, size.width - 140))
    }

    override func lineFragmentRect(forProposedRect proposed: NSRect, at index: Int, writingDirection: NSWritingDirection,
                                   remaining remainingRect: NSRectPointer?) -> NSRect {
        var line = super.lineFragmentRect(forProposedRect: proposed, at: index, writingDirection: writingDirection, remaining: remainingRect)
        let inset = min(sectionInset(at: index), max(0, line.width - 1))
        line.origin.x += inset
        line.size.width -= inset
        return line
    }
}

/// AppKit paints the code background across the column, independently of its line fragments.
final class CodeBox: NSTextBlock {
    override func drawBackground(withFrame frame: NSRect, in view: NSView?, characterRange range: NSRange, layoutManager: NSLayoutManager) {
        let column = layoutManager.textContainers.first as? PageColumn
        let inset = column?.sectionInset(at: range.location) ?? 0
        super.drawBackground(withFrame: frame.divided(atDistance: inset, from: .minXEdge).remainder,
                             in: view, characterRange: range, layoutManager: layoutManager)
    }
}

@MainActor
enum FontFamilies {
    static let all = NSFontManager.shared.availableFontFamilies.sorted()
    static let fixed = all.filter {
        NSFontManager.shared.font(withFamily: $0, traits: [], weight: 5, size: 13)?.isFixedPitch == true
    }
}

struct TypographySettings: View {
    @Binding var style: Typography
    @State private var section = "Fonts"

    var body: some View {
        VStack(spacing: 0) {
            Picker("Typography", selection: $section) {
                ForEach(["Fonts", "Headings", "Layout"], id: \.self) { Text($0) }
            }.labelsHidden().pickerStyle(.segmented).padding(.horizontal, 20).padding(.top, 12)
            Form {
                switch section {
                case "Headings": headings
                case "Layout": layout
                default: fonts
                }
            }
            HStack {
                Spacer()
                Button("Restore Typography Defaults") { style = Typography() }.disabled(style == Typography())
            }.padding(.horizontal, 20).padding(.bottom, 16)
        }
    }

    private func family(_ name: String, _ value: Binding<String>, mono: Bool = false) -> some View {
        Picker(name, selection: value) {
            Text("Default").tag("")
            ForEach(mono ? FontFamilies.fixed : FontFamilies.all, id: \.self) { Text($0) }
        }
    }

    @ViewBuilder private var fonts: some View {
        Section {
            family("Sidebar and tabs", $style.interface)
            family("Page text", $style.text)
            family("Code", $style.mono, mono: true)
            Stepper("Text size · \(Int(style.size)) pt", value: $style.size, in: 11...28)
            Stepper("Line spacing · \(Int(style.spacing)) pt", value: $style.spacing, in: 0...16)
        }
        Section("Preview") {
            VStack(alignment: .leading, spacing: 6) {
                Text("A page of notes").font(Font(Typography.font(style.size, bold: true)))
                Text("A first draft.\nAnother idea.").font(Font(Typography.font(style.size))).lineSpacing(style.spacing).lineLimit(2)
                Text("let count = 42").font(Font(Typography.font(Typography.code(1), code: true)))
            }.lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    @ViewBuilder private var headings: some View {
        Toggle("Color headings by level", isOn: $style.colorHeadings)
        Section {
            ForEach(0..<6, id: \.self) { index in
                HStack {
                    Text("Heading \(index + 1)").font(Font(Typography.font(CGFloat(20 - index), level: index + 1, bold: true)))
                        .lineLimit(1).minimumScaleFactor(0.65)
                    Spacer()
                    let app = AppState.shared
                    Circle().fill(Color(nsColor: style.color(index + 1, theme: app.theme(dark: app.showsDark))))
                        .frame(width: 12, height: 12).overlay(Circle().stroke(.secondary, lineWidth: 0.5))
                    Picker("Color", selection: $style.headings[index].ink) {
                        ForEach(Typography.Ink.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }.labelsHidden().frame(width: 115)
                    family("Font", $style.headings[index].family).labelsHidden().frame(width: 180)
                }
            }
        } footer: {
            Text("Automatic uses the theme’s colors. Default follows the page font.")
        }
    }

    @ViewBuilder private var layout: some View {
        Section {
            Stepper("Reading width · \(Int(style.readingWidth)) pt", value: $style.readingWidth, in: 360...1600, step: 20)
            Stepper("Editing width · \(Int(style.editingWidth)) pt", value: $style.editingWidth, in: 360...1600, step: 20)
            Picker("Page alignment", selection: $style.leftAligned) {
                Text("Center").tag(false)
                Text("Left").tag(true)
            }
            Picker("Editor line numbers", selection: $style.lineNumbers) {
                ForEach(Typography.Numbers.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
        }
        Section {
            Toggle("Indent sections by heading level", isOn: $style.indentSections)
            Stepper("Spaces per level · \(style.indentWidth)", value: $style.indentWidth, in: 1...8).disabled(!style.indentSections)
        }
        Section {
            Picker("Note covers", selection: $style.covers) {
                ForEach(Typography.Covers.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
        } footer: {
            Text("Use a local image in the note’s front matter, for example cover: images/banner.jpg.")
        }
    }
}
