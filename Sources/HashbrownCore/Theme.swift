import Foundation
#if canImport(AppKit)
import AppKit

public struct HBTheme: Equatable, Sendable, Identifiable {
    /// What settings store, and the name shown in menus.
    public var id: String
    public var name: String
    public var paper: NSColor
    public var ink: NSColor
    public var muted: NSColor
    public var accent: NSColor
    public var codeBackground: NSColor
    public var codeInk: NSColor
    public var rule: NSColor
    public var link: NSColor
    public var findCurrent: NSColor
    public var findOther: NSColor
    public var quoteBar: NSColor
    public var tableLine: NSColor
    public var tableHeader: NSColor
    public var selection: NSColor
    public var keyword: NSColor
    public var stringColor: NSColor
    public var numberColor: NSColor
    public var comment: NSColor
    public var diagramFill: NSColor
    public var diagramNode: NSColor
    public var diagramInk: NSColor
    public var diagramStroke: NSColor
    public var findInk: NSColor
    public var isDark: Bool
    /// The text font of the one file this theme draws: a family, or "" for the system's. Nil follows the setting.
    /// No theme comes with one. The page sets it, so all that's drawn with the page's theme has the file's font.
    public var textFamily: String?
    /// Note, tip, important, warning, caution. Empty means the stock colors for a light or dark page.
    public var callouts: [NSColor] = []

    /// The colour of a type's name in code.
    public var typeColor: NSColor
    /// The theme's main colour as the theme has it. (`accent` is the same colour made readable as text.)
    /// It fills the Edit button while it's on, tints the spot and leads the toolbar's wash.
    public var primary: NSColor
    /// Symbols drawn on `primary`: the pencil on the Edit button while it's on. At least 3:1 there.
    public var accentInk: NSColor
    /// The theme's second colour, beside its accent.
    public var second: NSColor
    /// The theme's highlight: what the find bar marks matches with.
    public var focus: NSColor
    private var commentWashRest: NSColor
    private var commentWashEmphasized: NSColor

    public static func current(dark: Bool) -> HBTheme { dark ? .dark : .light }

    /// The theme stored under `id`. One id can name a light theme and a dark one; a theme with only one
    /// look is shown on either page, so a dark theme can be the choice for both. An id from before these
    /// themes is read as the theme it became, and one that's unknown or was never set as the default.
    public static func named(_ id: String?, dark: Bool) -> HBTheme {
        let id = id.map { renamed[$0] ?? $0 }
        return all.first { $0.id == id && $0.isDark == dark } ?? all.first { $0.id == id }
            ?? all.first { $0.id == (dark ? defaultDarkID : defaultLightID) && $0.isDark == dark } ?? all[0]
    }

    /// The defaults. The light one is also what print and PDF use.
    public static let light = named(defaultLightID, dark: false)
    public static let dark = named(defaultDarkID, dark: true)
    /// Their names from when the themes were Hashbrown's own, Paper and Dracula.
    public static let paper = light
    public static let dracula = dark

    /// A theme from its palette. Text colors are moved toward black or white until they read at 4.5:1 on both
    /// the page and the code background, so a palette's dim comment gray stays legible without losing its hue.
    static func make(_ id: String, _ name: String, dark: Bool, paper: UInt32, ink: UInt32, muted: UInt32, accent: UInt32, code: UInt32, line: UInt32,
                     link: UInt32, find: UInt32, keyword: UInt32, string: UInt32, number: UInt32, node: UInt32, callouts: [UInt32],
                     comment: UInt32, type: UInt32, header: UInt32, accentInk: UInt32, second: UInt32, focus: UInt32) -> HBTheme {
        let page = hex(paper)
        // A light page's code and diagram boxes are a shade darker than the page, never lighter: Doom 64's near-white
        // boxes on its grey page read as holes in it (B8.5).
        let box = !dark && contrast(hex(code), .black) > contrast(page, .black) ? page.blended(withFraction: 0.06, of: .black)?.usingColorSpace(.sRGB) ?? hex(code) : hex(code)
        func text(_ value: UInt32) -> NSColor { readable(readable(hex(value), on: page, dark: dark), on: box, dark: dark) }
        let inkColor = text(ink)
        let linkColor = text(link)
        let primaryColor = hex(accent)
        let secondColor = hex(second)
        let focusColor = hex(focus)
        let washes = makeCommentWash(paper: page, ink: inkColor, link: linkColor, primary: primaryColor, second: secondColor, focus: focusColor, isDark: dark)
        return HBTheme(
            id: id, name: name, paper: page, ink: inkColor, muted: text(muted), accent: text(accent), codeBackground: box, codeInk: inkColor,
            rule: hex(line), link: linkColor, findCurrent: hex(find), findOther: hex(find, alpha: 0.35), quoteBar: primaryColor,
            tableLine: lifted(hex(line), on: page, dark: dark, to: tableLineContrast), tableHeader: hex(header), selection: hex(accent, alpha: dark ? 0.4 : 0.25),
            keyword: text(keyword), stringColor: text(string), numberColor: text(number), comment: text(comment),
            diagramFill: box, diagramNode: hex(node), diagramInk: readable(inkColor, on: hex(node), dark: dark), diagramStroke: text(muted),
            findInk: onHighlight(hex(find), page: page, ink: hex(ink)), isDark: dark, callouts: callouts.map(text),
            typeColor: text(type), primary: primaryColor,
            // The theme's own colour for it, unless that reads below what a symbol needs on the primary.
            accentInk: contrast(hex(accentInk), primaryColor) >= 3 ? hex(accentInk) : onHighlight(primaryColor, page: page, ink: hex(ink)),
            second: secondColor, focus: focusColor,
            commentWashRest: washes.rest, commentWashEmphasized: washes.emphasized)
    }

    /// The colour of text on a find highlight: whichever of the page and its ink reads better there, moved
    /// toward white or black, whichever the highlight is further from, until it reads at 4.5:1. A theme's
    /// highlight can be a pale yellow or a deep blue.
    static func onHighlight(_ highlight: NSColor, page: NSColor, ink: NSColor) -> NSColor {
        let base = contrast(page, highlight) >= contrast(ink, highlight) ? page : ink
        return readable(base, on: highlight, dark: contrast(.white, highlight) > contrast(.black, highlight))
    }

    /// WCAG contrast between two opaque colors, 1 to 21.
    public static func contrast(_ a: NSColor, _ b: NSColor) -> CGFloat {
        func luminance(_ color: NSColor) -> CGFloat {
            let c = color.usingColorSpace(.sRGB) ?? color
            func channel(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * channel(c.redComponent) + 0.7152 * channel(c.greenComponent) + 0.0722 * channel(c.blueComponent)
        }
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// Perceptual color difference between two opaque sRGB colors in CIE 1976 L*a*b* (ΔE*, D65).
    /// Measures both lightness and chromatic separation without distorting near-black dark themes
    /// (CIELAB's linear foot below 0.008856 avoids the infinite slope of a bare cube root near zero).
    public static func colorDistance(_ a: NSColor, _ b: NSColor) -> CGFloat {
        func lab(_ color: NSColor) -> (L: Double, a: Double, b: Double) {
            let c = color.usingColorSpace(.sRGB) ?? color
            func linear(_ v: CGFloat) -> Double {
                let d = Double(v)
                return d <= 0.04045 ? d / 12.92 : pow((d + 0.055) / 1.055, 2.4)
            }
            let r = linear(c.redComponent), g = linear(c.greenComponent), bl = linear(c.blueComponent)
            let x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * bl) / 0.95047
            let y = (0.2126729 * r + 0.7151522 * g + 0.0721750 * bl)
            let z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * bl) / 1.08883
            func f(_ t: Double) -> Double { t > 0.008856451679 ? cbrt(t) : (7.787037037 * t + 16.0 / 116.0) }
            let fx = f(x), fy = f(y), fz = f(z)
            return (116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz))
        }
        let p = lab(a), q = lab(b)
        let dL = p.L - q.L, da = p.a - q.a, db = p.b - q.b
        return CGFloat(sqrt(dL * dL + da * da + db * db))
    }

    /// `color`, moved toward white on a dark page or black on a light one until it reads at 4.5:1 there.
    static func readable(_ color: NSColor, on paper: NSColor, dark: Bool) -> NSColor {
        lifted(color, on: paper, dark: dark, to: 4.5)
    }

    /// How far a table's lines stand off the page, at least: GitHub's were 1.28:1 and Everforest's 1.21:1, faint
    /// enough to lose the grid (B8.5). Higher draws every theme's grid darker.
    static let tableLineContrast: CGFloat = 1.4

    /// The colour moved toward white (on a dark page) or black, in small steps, until it reads at `ratio` on `paper`.
    static func lifted(_ color: NSColor, on paper: NSColor, dark: Bool, to ratio: CGFloat) -> NSColor {
        var result = color
        var step = 0
        while contrast(result, paper) < ratio, step < 25 {
            step += 1
            result = color.blended(withFraction: CGFloat(step) * 0.04, of: dark ? .white : .black)?.usingColorSpace(.sRGB) ?? result
        }
        return result
    }

    public func calloutColor(_ kind: CalloutKind) -> NSColor {
        if let index = CalloutKind.allCases.firstIndex(of: kind), callouts.indices.contains(index) { return callouts[index] }
        switch kind {
        case .note: return Self.hex(isDark ? 0x8BE9FD : 0x1B6690)
        case .tip: return Self.hex(isDark ? 0x50FA7B : 0x2D7338)
        case .important: return Self.hex(isDark ? 0xCBA6FB : 0x6E44AA)
        case .warning: return Self.hex(isDark ? 0xFFB86C : 0x925400)
        case .caution: return Self.hex(isDark ? 0xFF7A7A : 0xAE2F27)
        }
    }

    public func color(for kind: HighlightSpan.Kind) -> NSColor {
        switch kind {
        case .keyword: return keyword
        case .type: return typeColor
        case .string: return stringColor
        case .number: return numberColor
        case .comment: return comment
        case .plain: return codeInk
        case .key: return keyColor
        }
    }

    /// A JSON key's colour: the theme's type colour, or the first of its keyword, accent and link colours that's
    /// clearly not its string colour. In many themes keys and strings were one colour.
    public var keyColor: NSColor {
        func apart(_ color: NSColor) -> Bool {
            guard let a = color.usingColorSpace(.sRGB), let b = stringColor.usingColorSpace(.sRGB) else { return false }
            return abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent) >= 0.25
        }
        return [typeColor, keyword, accent, link].first(where: apart) ?? typeColor
    }

    public static func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: alpha
        )
    }

    /// Soft tint laid behind commented words, keeping both body ink and links at WCAG AA (4.5:1) and clearly
    /// separated from `paper` (in CIELAB ΔE*) in every light and dark theme.
    public func commentWash(emphasized: Bool) -> NSColor {
        emphasized ? commentWashEmphasized : commentWashRest
    }

    private struct WashPick {
        let color: NSColor
        let restAlpha: CGFloat
        let emphAlpha: CGFloat
        let restDelta: CGFloat
        let emphDelta: CGFloat
    }

    private static func makeCommentWash(paper: NSColor, ink: NSColor, link: NSColor, primary: NSColor,
                                        second: NSColor, focus: NSColor, isDark: Bool) -> (rest: NSColor, emphasized: NSColor) {
        let base = primary.usingColorSpace(.sRGB) ?? primary
        let minRatio: CGFloat = 4.5
        // Target perceptual separation against `paper` in CIELAB ΔE* (D65):
        // - Light themes stay soft (target 8.0, floor 6.0, gently above Solar Dusk's original 5.78 baseline).
        // - Dark themes sit higher (target 16.0, floor 10.0) so dark washes read clearly at rest across every theme.
        let restTarget: CGFloat = isDark ? 16.0 : 8.0
        let emphTarget: CGFloat = isDark ? 26.0 : 14.0
        let restFloor: CGFloat = isDark ? 10.0 : 6.0
        let emphGap: CGFloat = isDark ? 4.5 : 3.0
        let maxAlphaCap: CGFloat = isDark ? 0.85 : 0.72

        func fits(_ color: NSColor, _ alpha: CGFloat) -> Bool {
            let bg = BarWash.lay(color, alpha, over: paper)
            return contrast(ink, bg) >= minRatio && contrast(link, bg) >= minRatio
        }
        func maxSafeAlpha(for color: NSColor) -> CGFloat {
            if fits(color, maxAlphaCap) { return maxAlphaCap }
            var lo: CGFloat = 0, hi = maxAlphaCap
            for _ in 0..<14 {
                let mid = (lo + hi) / 2
                if fits(color, mid) { lo = mid } else { hi = mid }
            }
            return lo
        }
        func alphaForDelta(_ target: CGFloat, color: NSColor, limit: CGFloat) -> (alpha: CGFloat, delta: CGFloat) {
            let maxD = colorDistance(BarWash.lay(color, limit, over: paper), paper)
            if maxD <= target { return (limit, maxD) }
            var lo: CGFloat = 0, hi = limit
            for _ in 0..<14 {
                let mid = (lo + hi) / 2
                let d = colorDistance(BarWash.lay(color, mid, over: paper), paper)
                if d < target { lo = mid } else { hi = mid }
            }
            return (hi, colorDistance(BarWash.lay(color, hi, over: paper), paper))
        }
        func hueVariants(of color: NSColor) -> [NSColor] {
            let rgb = color.usingColorSpace(.sRGB) ?? color
            var out: [NSColor] = [rgb]
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            rgb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            guard s >= 0.05 else { return out }
            let brightnesses: [CGFloat] = isDark
                ? [b, min(1, b * 1.15), 0.75, 0.58, 0.45, 0.35, 0.27, 0.20]
                : [b, min(1, b * 1.15), 0.94, 0.98, 1.0, 0.85]
            let saturations: [CGFloat] = isDark
                ? [s, min(1, max(s, 0.78)), 0.95, 1.0]
                : [s, min(1, max(s, 0.65)), 0.88, 1.0]
            for sat in saturations {
                for bri in brightnesses {
                    if let candidate = NSColor(hue: h, saturation: sat, brightness: bri, alpha: 1).usingColorSpace(.sRGB) {
                        out.append(candidate)
                    }
                }
            }
            return out
        }

        // Tier 1: stay in `primary`'s own hue whenever it clears the visibility floor.
        let tier1 = hueVariants(of: base)
        // Tier 2: fall back to the theme's `second` or `focus` hue only if `primary`'s hue is AA-starved.
        let tier2 = hueVariants(of: second) + hueVariants(of: focus)
        // Tier 3: last-resort luminance-neutral tint for themes whose `ink`/`link` sit right on 4.5:1 on `paper`.
        var tier3: [NSColor] = []
        if isDark {
            for hue in [CGFloat(0.66), 0.74, 0.58] {
                for bri in [CGFloat(0.42), 0.34, 0.26] {
                    if let c = NSColor(hue: hue, saturation: 1.0, brightness: bri, alpha: 1).usingColorSpace(.sRGB) {
                        tier3.append(c)
                    }
                }
            }
        } else {
            for hue in [CGFloat(0.14), 0.16, 0.12] {
                for sat in [CGFloat(0.45), 0.70, 0.95] {
                    if let c = NSColor(hue: hue, saturation: sat, brightness: 1.0, alpha: 1).usingColorSpace(.sRGB) {
                        tier3.append(c)
                    }
                }
            }
        }

        func score(_ p: WashPick) -> CGFloat { min(p.restDelta, restTarget) * 2.5 + min(p.emphDelta, emphTarget) }
        func clearsFloor(_ p: WashPick) -> Bool { p.restDelta >= restFloor && p.emphDelta >= p.restDelta + emphGap && p.emphAlpha > p.restAlpha }
        func hitsTarget(_ p: WashPick) -> Bool { p.restDelta >= restTarget * 0.98 && p.emphDelta >= emphTarget * 0.98 && p.emphAlpha > p.restAlpha }

        var overallBest: WashPick?
        for group in [tier1, tier2, tier3] {
            var tierBest: WashPick?
            for candidate in group {
                let aMax = maxSafeAlpha(for: candidate)
                guard aMax > 0.01 else { continue }
                let emph = alphaForDelta(emphTarget, color: candidate, limit: aMax)
                let rest = alphaForDelta(restTarget, color: candidate, limit: emph.alpha * 0.66)
                guard emph.alpha > rest.alpha else { continue }
                let pick = WashPick(color: candidate, restAlpha: rest.alpha, emphAlpha: emph.alpha, restDelta: rest.delta, emphDelta: emph.delta)
                if hitsTarget(pick) {
                    return (pick.color.withAlphaComponent(pick.restAlpha), pick.color.withAlphaComponent(pick.emphAlpha))
                }
                if tierBest == nil || score(pick) > score(tierBest!) { tierBest = pick }
                if overallBest == nil || score(pick) > score(overallBest!) { overallBest = pick }
            }
            if let tierBest, clearsFloor(tierBest) {
                return (tierBest.color.withAlphaComponent(tierBest.restAlpha), tierBest.color.withAlphaComponent(tierBest.emphAlpha))
            }
        }
        let chosen = overallBest ?? WashPick(color: base, restAlpha: 0, emphAlpha: 0, restDelta: 0, emphDelta: 0)
        return (chosen.color.withAlphaComponent(chosen.restAlpha), chosen.color.withAlphaComponent(chosen.emphAlpha))
    }
}

/// The colour the top bar takes from the theme: a soft wash behind its plain icons, and the tint of
/// the supporter's spot, the one coloured capsule. The strengths are the design's, the same for every
/// theme, and `testTheBarsWashKeepsItsWordsReadable` works out what they do to the bar's words.
public enum BarWash {
    /// The wash from the window's leading edge to its trailing one: where each colour sits, and how strong.
    public static func stops(_ theme: HBTheme) -> [(at: CGFloat, color: NSColor)] {
        let (lead, middle, trail): (CGFloat, CGFloat, CGFloat) = theme.isDark ? (0.36, 0.20, 0.26) : (0.13, 0.07, 0.10)
        return [(0, theme.primary.withAlphaComponent(lead)), (0.38, theme.primary.withAlphaComponent(middle)),
                (0.68, theme.second.withAlphaComponent(middle)), (1, theme.focus.withAlphaComponent(trail))]
    }

    /// The primary laid over the spot's glass, and its rim.
    public static func spotTint(_ theme: HBTheme) -> CGFloat { theme.isDark ? 0.18 : 0.10 }
    public static func spotRim(_ theme: HBTheme) -> CGFloat { theme.isDark ? 0.55 : 0.45 }
    /// How strongly the spot's name and its small words are drawn, of the label colour. The small words
    /// are a step above the system's secondary label (0.52 dark, 0.50 light), to keep their contrast on
    /// the tinted glass.
    public static func name(_ theme: HBTheme) -> CGFloat { theme.isDark ? 1 : 0.95 }
    public static func smallWords(_ theme: HBTheme) -> CGFloat {
        // The design's strength, and more where a theme's primary is bright enough to need it (Monokai Pro's
        // yellow): never less readable than the same words on the plain glass of before.
        let label = theme.isDark ? HBTheme.hex(0xFFFFFF) : HBTheme.hex(0x000000)
        let plain = glass(over: theme.paper, dark: theme.isDark)
        let before = HBTheme.contrast(lay(label, theme.isDark ? 0.52 : 0.50, over: plain), plain)
        let spot = spotGlass(theme)
        var strength: CGFloat = theme.isDark ? 0.74 : 0.54
        while strength < 1, HBTheme.contrast(lay(label, strength, over: spot), spot) < before { strength += 0.02 }
        return min(strength, 1)
    }

    /// The window's own colour, which the sidebar sits on and the page's panel is set into: the paper, a step
    /// darker.
    public static func ground(_ theme: HBTheme) -> NSColor {
        lay(HBTheme.hex(0x000000), theme.isDark ? 0.3 : 0.05, over: theme.paper)
    }

    /// One opaque colour laid over another at a strength, in sRGB, as the screen composites them.
    /// (`NSColor.blended` mixes in another colour space, and comes out a little different.)
    static func lay(_ top: NSColor, _ strength: CGFloat, over under: NSColor) -> NSColor {
        let (t, u) = (top.usingColorSpace(.sRGB) ?? top, under.usingColorSpace(.sRGB) ?? under)
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a * strength + b * (1 - strength) }
        return NSColor(srgbRed: mix(t.redComponent, u.redComponent), green: mix(t.greenComponent, u.greenComponent), blue: mix(t.blueComponent, u.blueComponent), alpha: 1)
    }

    /// What the spot's capsule lays over the bar, under its tint: 30% black on a dark page, 50% white on a
    /// light one. (What the system's glass measured on the built bar, when the spot was glass.)
    public static func veil(_ theme: HBTheme) -> NSColor {
        (theme.isDark ? HBTheme.hex(0x000000) : HBTheme.hex(0xFFFFFF)).withAlphaComponent(theme.isDark ? 0.30 : 0.50)
    }

    /// The colour of a toolbar icon that's on: the theme's accent, moved toward the bar's black or white in
    /// the few themes where the wash at the bar's trailing end leaves the accent under 3:1.
    public static func lit(_ theme: HBTheme) -> NSColor {
        let label = theme.isDark ? HBTheme.hex(0xFFFFFF) : HBTheme.hex(0x000000)
        let under = stops(theme).suffix(2).map { lay($0.color.withAlphaComponent(1), $0.color.alphaComponent, over: theme.paper) }
        var strength: CGFloat = 0, ink = theme.accent
        while strength < 1, under.contains(where: { HBTheme.contrast(ink, $0) < 3.2 }) {
            strength += 0.05
            ink = lay(label, strength, over: theme.accent)
        }
        return ink
    }

    /// The veil over a colour, flattened.
    static func glass(over color: NSColor, dark: Bool) -> NSColor {
        lay(dark ? HBTheme.hex(0x000000) : HBTheme.hex(0xFFFFFF), dark ? 0.30 : 0.50, over: color)
    }

    /// What the spot's words sit on, flattened: the page, the wash where the spot is (the middle of the
    /// window), the glass, then the tint.
    static func spotGlass(_ theme: HBTheme) -> NSColor {
        let stops = stops(theme)
        // Between the stops at 0.38 and 0.68, four tenths of the way: the primary and the second colour.
        let wash = lay(stops[2].color.withAlphaComponent(1), 0.4, over: stops[1].color.withAlphaComponent(1))
        let washed = lay(wash, stops[1].color.alphaComponent, over: theme.paper)
        return lay(theme.primary, spotTint(theme), over: glass(over: washed, dark: theme.isDark))
    }
}

public enum HBMetrics {
    /// Longest prose line, about 70 characters of 16pt body text.
    public static func measure(_ zoom: CGFloat) -> CGFloat { 700 * zoom }
    public static func body(_ zoom: CGFloat) -> CGFloat { 16 * zoom }
    public static func code(_ zoom: CGFloat) -> CGFloat { 13.6 * zoom }
    public static func heading(_ level: Int, zoom: CGFloat) -> CGFloat {
        let sizes = [32.0, 24, 20, 16, 14, 13.6]
        let size = sizes[min(max(level, 1), 6) - 1]
        return size * zoom
    }

    /// A column can wrap even an unbroken token; its content never sets the scrolling floor.
    public static func columnFloor(natural: CGFloat, zoom: CGFloat) -> CGFloat {
        Swift.min(natural, 120 * zoom)
    }

    /// The page's side margin for its width: 64 points on a page of 640 or wider, down to 16 on one of 240, so a narrow
    /// page (beside the sidebar and the Markdown) keeps its width for text. It was 64 at every width.
    public static func pageMargin(width: CGFloat) -> CGFloat {
        Swift.min(64, Swift.max(16, 16 + (width - 240) * 0.12))
    }

    /// Auto table layout: natural widths if they fit, else each column keeps its longest word
    /// and the spare width is shared by how much each column still wants.
    public static func columnWidths(natural: [CGFloat], minimum: [CGFloat], available: CGFloat) -> [CGFloat] {
        let minimum = zip(natural, minimum).map { Swift.min($0, $1) }
        let full = natural.reduce(0, +)
        let floor = minimum.reduce(0, +)
        guard full > available, available > 0, floor > 0 else { return natural }
        if floor >= available { return minimum.map { $0 * available / floor } }
        let spare = (available - floor) / (full - floor)
        return zip(natural, minimum).map { $1 + ($0 - $1) * spare }
    }
}
#endif
