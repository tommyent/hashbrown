import AppKit
import SwiftUI

/// A theme with the looks it has, one entry per id: the Paint Box's paints.
struct ThemePair: Identifiable, Equatable {
    let id: String
    let name: String
    let light: HBTheme?
    let dark: HBTheme?

    static func == (a: ThemePair, b: ThemePair) -> Bool { a.id == b.id }

    var both: Bool { light != nil && dark != nil }
    var any: HBTheme { light ?? dark ?? .paper }
    func has(dark wanted: Bool) -> Bool { wanted ? dark != nil : light != nil }
    /// The look a page of that kind gets: its own, or the only one the theme has.
    func look(dark wanted: Bool) -> HBTheme { (wanted ? dark : light) ?? any }
    /// What VoiceOver reads for the paint, which has no words of its own.
    var spoken: String { "\(name), " + (both ? "light and dark" : light != nil ? "light only" : "dark only") }

    /// Rainbow order by the theme's main colour; greys last, light to dark.
    var hueKey: Double {
        guard let c = any.primary.usingColorSpace(.sRGB) else { return 3 }
        let (h, s, b) = (Double(c.hueComponent), Double(c.saturationComponent), Double(c.brightnessComponent))
        if s < 0.22 || b < 0.2 { return 2 + (1 - b) }
        return h > 0.94 ? h - 1 : h
    }

    static let all: [ThemePair] = {
        var ids: [String] = []
        for theme in HBTheme.all where !ids.contains(theme.id) { ids.append(theme.id) }
        return ids.map { id in
            let light = HBTheme.all.first { $0.id == id && !$0.isDark }
            let dark = HBTheme.all.first { $0.id == id && $0.isDark }
            return ThemePair(id: id, name: (light ?? dark)?.name ?? id, light: light, dark: dark)
        }
    }()

    static let byHue = all.sorted { $0.hueKey < $1.hueKey }
    static func named(_ id: String) -> ThemePair? { all.first { $0.id == id } }

    /// For one page: the themes with that look first, then the ones with only the other look, which a page
    /// of either kind can have.
    static func forPage(dark: Bool) -> (own: [ThemePair], other: [ThemePair]) {
        (byHue.filter { $0.has(dark: dark) }, byHue.filter { !$0.has(dark: dark) })
    }

    /// Type to jump: the first theme, by name, that starts with what was typed, else the first that has it.
    static func jump(_ typed: String, in pairs: [ThemePair]) -> ThemePair? {
        let typed = typed.trimmingCharacters(in: .whitespaces)
        guard !typed.isEmpty else { return nil }
        let named = pairs.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return named.first { $0.name.lowercased().hasPrefix(typed.lowercased()) } ?? named.first { $0.name.localizedCaseInsensitiveContains(typed) }
    }
}

/// Settings › Appearance: the page's appearance, the light and dark pages as two tiny real pages in their
/// themes, and a tray of every theme's paint. Pick a page, then a paint. Hovering a paint, or typing its name,
/// tries it on the page first. Fits the Settings window as it is, with nothing to scroll.
struct PaintBox: View {
    @ObservedObject private var app = AppState.shared
    /// The page a paint goes to: the dark one or the light one. The one showing now, to begin with.
    @State private var forDark = PaintBox.showingDark
    @State private var hover: String?
    /// The paint the keyboard is on: typing a name, or the arrows.
    @State private var keyed: String?
    @State private var typed = ""
    @State private var typedAt = Date.distantPast
    @FocusState private var trayFocused: Bool
    @AppStorage(TopBar.wash, store: .hashbrown) private var barWash = true
    static let perRow = 13

    /// Whether the page shows its dark look now.
    @MainActor static var showingDark: Bool {
        switch AppState.shared.appearance {
        case .dark: true
        case .paper: false
        case .system: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        }
    }

    /// A paint picked for a page.
    @MainActor static func choose(_ pair: ThemePair, forDark: Bool) {
        if forDark { AppState.shared.darkTheme = pair.id } else { AppState.shared.lightTheme = pair.id }
    }

    private var trying: String? { hover ?? keyed }
    private var current: String { forDark ? app.darkTheme : app.lightTheme }
    private var shown: [ThemePair] { let (own, other) = ThemePair.forPage(dark: forDark); return own + other + app.importedPairs }

    var body: some View {
        let (own, other) = ThemePair.forPage(dark: forDark)
        VStack(spacing: 12) {
            Picker("Page appearance", selection: $app.appearance) {
                // The names the View menu uses; "Always Light" read oddly to the owner (2026-12-09).
                ForEach(AppState.Appearance.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 330)
            .accessibilityLabel("Page appearance")
            HStack(spacing: 16) {
                card(dark: false)
                card(dark: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                tray(own)
                HStack(spacing: 6) {
                    Text(forDark ? "Only light, and fine on a dark page too" : "Only dark, and fine on a light page too")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Rectangle().fill(Color.primary.opacity(0.12)).frame(height: 0.5)
                }
                .padding(.horizontal, 4)
                tray(other)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.045)))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(trayFocused ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.08), lineWidth: trayFocused ? 1.5 : 0.5))
            .focusable()
            .focused($trayFocused)
            .focusEffectDisabled()
            .onKeyPress(phases: .down) { key($0) }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(forDark ? "Themes for the dark page" : "Themes for the light page")
            HStack(spacing: 12) {
                Toggle("Gradient in the top bar", isOn: $barWash)
                    .toggleStyle(.switch)
                    .help("The theme’s colours behind the tabs. Off, the tabs sit on the window.")
                HStack(spacing: 0) {
                    ForEach(app.importedPairs.prefix(3)) { pair in paint(pair, size: 17) }
                }
                Menu("Custom Themes") { CustomThemeMenu(forDark: forDark) }.fixedSize()
            }
            .controlSize(.small)
            Text("Pick a page above, then a paint. A split paint is a theme with a light look and a dark one. Hover to try it on the page; type a name to jump to it. Print and PDF use \(HBTheme.light.name).")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .frame(width: SettingsView.size.width, height: SettingsView.size.height, alignment: .top)
        .onAppear { trayFocused = true }
    }

    /// A page, in its theme or in the paint being tried on it. A click picks it as the page paints go to.
    private func card(dark: Bool) -> some View {
        let id = (dark == forDark ? trying : nil) ?? (dark ? app.darkTheme : app.lightTheme)
        let pair = app.pair(id) ?? ThemePair.all[0]
        let previewing = dark == forDark && trying != nil
        let target = dark == forDark
        return Button { forDark = dark; keyed = nil } label: {
            VStack(alignment: .leading, spacing: 6) {
                MiniPage(theme: pair.look(dark: dark), scale: 1.12)
                    .frame(height: 122)
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                    .overlay(alignment: .topTrailing) {
                        if dark == PaintBox.showingDark {
                            Text("Showing now").font(.system(size: 9, weight: .semibold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(.regularMaterial))
                                .padding(.top, 14).padding(.trailing, 6)
                        }
                    }
                    .padding(3)
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(target ? Color.accentColor : .clear, lineWidth: 2.5))
                HStack(spacing: 6) {
                    Image(systemName: dark ? "moon" : "sun.max").foregroundStyle(.secondary)
                    Text(dark ? "Dark page" : "Light page").foregroundStyle(.secondary)
                    Spacer()
                    Text(previewing ? "\(pair.name)?" : pair.name).font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(previewing ? Color.accentColor : Color.primary)
                        .lineLimit(1)
                }
                .font(.system(size: 12))
                .padding(.horizontal, 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(dark ? "Dark page" : "Light page"), \(pair.name)")
        .accessibilityAddTraits(target ? .isSelected : [])
        .accessibilityHint("Paints picked below go to this page")
    }

    private func tray(_ pairs: [ThemePair]) -> some View {
        let rows = stride(from: 0, to: pairs.count, by: Self.perRow).map { Array(pairs[$0..<min($0 + Self.perRow, pairs.count)]) }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(rows.indices, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(rows[row]) { pair in paint(pair) }
                }
            }
        }
    }

    private func paint(_ pair: ThemePair, size: CGFloat = 27) -> some View {
        Button { Self.choose(pair, forDark: forDark); keyed = nil } label: {
            PaintDot(pair: pair, size: size, selected: pair.id == current, lifted: pair.id == trying)
        }
        .buttonStyle(.plain)
        .onHover { over in
            if over { hover = pair.id } else if hover == pair.id { hover = nil }
        }
        .help(pair.name)
        .accessibilityLabel(pair.spoken)
        .accessibilityAddTraits(pair.id == current ? .isSelected : [])
    }

    /// Typing a name jumps to its paint, and tries it on the page; the arrows move along the tray; Return or
    /// Space picks it; Escape lets it go.
    private func key(_ press: KeyPress) -> KeyPress.Result {
        let order = shown
        let at = keyed.flatMap { id in order.firstIndex { $0.id == id } } ?? order.firstIndex { $0.id == current } ?? 0
        func move(_ by: Int) -> KeyPress.Result {
            keyed = order[min(max(at + by, 0), order.count - 1)].id
            return .handled
        }
        switch press.key {
        case .leftArrow: return move(-1)
        case .rightArrow: return move(1)
        case .upArrow: return move(-Self.perRow)
        case .downArrow: return move(Self.perRow)
        case .return, .space:
            guard let keyed, let pair = app.pair(keyed) else { return .ignored }
            Self.choose(pair, forDark: forDark)
            self.keyed = nil
            return .handled
        case .escape:
            guard keyed != nil else { return .ignored }
            keyed = nil
            return .handled
        default:
            guard press.modifiers.isDisjoint(with: [.command, .control]), press.characters.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == " " || $0 == "'" }),
                  !press.characters.isEmpty else { return .ignored }
            typed = Date().timeIntervalSince(typedAt) > 1 ? press.characters : typed + press.characters
            typedAt = Date()
            if let pair = ThemePair.jump(typed, in: order) { keyed = pair.id }
            return .handled
        }
    }
}

/// A theme's paint: its page colour with its main colour in the middle. A theme with two looks is split
/// corner to corner, light half and dark half, each with its own main colour.
struct PaintDot: View {
    let pair: ThemePair
    var size: CGFloat = 30
    var selected = false
    var lifted = false

    var body: some View {
        Canvas { context, area in
            let (w, h) = (area.width, area.height)
            let whole = CGRect(origin: .zero, size: area)
            context.clip(to: Path(ellipseIn: whole))
            if let light = pair.light, let dark = pair.dark {
                context.fill(Path(whole), with: .color(Color(nsColor: light.paper)))
                var half = Path()
                half.move(to: CGPoint(x: w, y: 0))
                half.addLine(to: CGPoint(x: w, y: h))
                half.addLine(to: CGPoint(x: 0, y: h))
                half.closeSubpath()
                context.fill(half, with: .color(Color(nsColor: dark.paper)))
                context.fill(Path(ellipseIn: CGRect(x: w * 0.16, y: h * 0.16, width: w * 0.32, height: h * 0.32)), with: .color(Color(nsColor: light.primary)))
                context.fill(Path(ellipseIn: CGRect(x: w * 0.52, y: h * 0.52, width: w * 0.32, height: h * 0.32)), with: .color(Color(nsColor: dark.primary)))
            } else {
                let theme = pair.any
                context.fill(Path(whole), with: .color(Color(nsColor: theme.paper)))
                context.fill(Path(ellipseIn: whole.insetBy(dx: w * 0.26, dy: h * 0.26)), with: .color(Color(nsColor: theme.primary)))
                context.fill(Path(ellipseIn: CGRect(x: w * 0.64, y: h * 0.60, width: w * 0.2, height: h * 0.2)), with: .color(Color(nsColor: theme.second)))
            }
        }
        .frame(width: size, height: size)
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
        .scaleEffect(lifted ? 1.18 : 1)
        .shadow(color: .black.opacity(lifted ? 0.3 : 0), radius: 4, y: 2)
        .padding(3.5)
        .overlay(Circle().strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2.5))
        .accessibilityHidden(true)
    }
}

/// A tiny page in a theme: the bar's wash, a heading, a sentence with a link, code in its colours and a table.
struct MiniPage: View {
    let theme: HBTheme
    var scale: CGFloat = 1

    private func color(_ color: NSColor) -> Color { Color(nsColor: color) }

    var body: some View {
        let s = scale
        VStack(alignment: .leading, spacing: 0) {
            LinearGradient(stops: BarWash.stops(theme).map { .init(color: color($0.color), location: $0.at) }, startPoint: .leading, endPoint: .trailing)
                .frame(height: 9 * s)
            VStack(alignment: .leading, spacing: 4.5 * s) {
                Text("Field Notes").font(.system(size: 13 * s, weight: .bold)).foregroundColor(color(theme.ink))
                (Text("Tides turn at noon. ").foregroundColor(color(theme.ink)) + Text("See the chart").foregroundColor(color(theme.link)).underline()
                 + Text(" for more.").foregroundColor(color(theme.ink)))
                    .font(.system(size: 8 * s)).lineLimit(1)
                code(s)
                table(s)
            }
            .padding(.horizontal, 8 * s)
            .padding(.top, 5 * s)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(color(theme.paper))
        .accessibilityHidden(true)
    }

    private func code(_ s: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 1.5 * s) {
            (Text("let ").foregroundColor(color(theme.keyword)) + Text("tide: ").foregroundColor(color(theme.codeInk))
             + Text("Level").foregroundColor(color(theme.typeColor)) + Text(" = ").foregroundColor(color(theme.codeInk))
             + Text("\"high\"").foregroundColor(color(theme.stringColor)))
            (Text("chart(").foregroundColor(color(theme.codeInk)) + Text("42").foregroundColor(color(theme.numberColor))
             + Text(")  ").foregroundColor(color(theme.codeInk)) + Text("// at noon").foregroundColor(color(theme.comment)))
        }
        .font(.system(size: 7 * s, design: .monospaced)).lineLimit(1)
        .padding(.horizontal, 5 * s).padding(.vertical, 4 * s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 3 * s).fill(color(theme.codeBackground)))
    }

    private func table(_ s: CGFloat) -> some View {
        let rows = [["Day", "Low", "High"], ["Mon", "4:12", "10:30"]]
        return VStack(spacing: 0) {
            ForEach(rows.indices, id: \.self) { r in
                HStack(spacing: 0) {
                    ForEach(rows[r].indices, id: \.self) { c in
                        Text(rows[r][c]).font(.system(size: 6.5 * s, weight: r == 0 ? .semibold : .regular)).foregroundColor(color(theme.ink))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 3 * s).padding(.vertical, 1.5 * s)
                            .overlay(Rectangle().stroke(color(theme.tableLine), lineWidth: 0.5))
                    }
                }
                .background(r == 0 ? color(theme.tableHeader) : .clear)
            }
        }
    }
}
