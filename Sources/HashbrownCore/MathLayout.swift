import Foundation
#if canImport(AppKit)
import AppKit
import CoreText

public enum MathRenderer {
    public static func image(latex: String, fontSize: CGFloat, color: NSColor, display: Bool) -> NSImage {
        let size = display ? fontSize * 1.15 : fontSize
        let box = MathParser.layout(latex, fontSize: size, display: display)
        let scale: CGFloat = 2
        let pad: CGFloat = 1
        let width = max(4, box.width + pad * 2)
        let height = max(4, box.ascent + box.descent + pad * 2)
        let pixelW = max(1, Int(ceil(width * scale)))
        let pixelH = max(1, Int(ceil(height * scale)))
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return NSImage(size: NSSize(width: width, height: height))
        }
        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(color.cgColor)
        let baseline = pad + box.descent
        box.draw(ctx, x: pad, baseline: baseline, color: color.cgColor)
        guard let cg = ctx.makeImage() else {
            return NSImage(size: NSSize(width: width, height: height))
        }
        let image = NSImage(cgImage: cg, size: NSSize(width: width, height: height))
        image.isTemplate = false
        image.accessibilityDescription = latex
        // Its baseline, for setting it in a line of text: the part above is the alignment rect.
        image.alignmentRect = NSRect(x: 0, y: baseline, width: width, height: height - baseline)
        return image
    }
}

final class MathBox {
    var width: CGFloat
    var ascent: CGFloat
    var descent: CGFloat
    var drawImpl: (CGContext, CGFloat, CGFloat, CGColor) -> Void

    init(width: CGFloat, ascent: CGFloat, descent: CGFloat, draw: @escaping (CGContext, CGFloat, CGFloat, CGColor) -> Void) {
        self.width = width
        self.ascent = ascent
        self.descent = descent
        self.drawImpl = draw
    }

    func draw(_ ctx: CGContext, x: CGFloat, baseline: CGFloat, color: CGColor) {
        drawImpl(ctx, x, baseline, color)
    }

    static func empty() -> MathBox {
        MathBox(width: 0, ascent: 0, descent: 0) { _, _, _, _ in }
    }

    /// A big operator's sign, measured by its ink: its limits go at its top and foot, which the font's ascent and
    /// descent don't give (they put an integral's upper limit halfway up it).
    static func sign(_ text: String, size: CGFloat) -> MathBox {
        let box = glyph(text, size: size, italic: false)
        let attr = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size)])
        let ink = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(attr), .useGlyphPathBounds)
        guard ink.height > 0 else { return box }
        return MathBox(width: max(box.width, ink.maxX), ascent: max(0, ink.maxY), descent: max(0, -ink.minY), draw: box.drawImpl)
    }

    /// A big operator's limits: above and below it, centred (a display sum), or at its top and foot on its right, the
    /// lower tucked in under its slant (an integral).
    static func limits(base: MathBox, sup: MathBox?, sub: MathBox?, stacked: Bool) -> MathBox {
        let gap: CGFloat = 2
        if stacked {
            let width = max(base.width, sup?.width ?? 0, sub?.width ?? 0)
            let ascent = base.ascent + (sup.map { $0.ascent + $0.descent + gap } ?? 0)
            let descent = base.descent + (sub.map { $0.ascent + $0.descent + gap } ?? 0)
            return MathBox(width: width, ascent: ascent, descent: descent) { ctx, x, baseline, color in
                base.draw(ctx, x: x + (width - base.width) / 2, baseline: baseline, color: color)
                sup?.draw(ctx, x: x + (width - (sup?.width ?? 0)) / 2, baseline: baseline + base.ascent + gap + (sup?.descent ?? 0), color: color)
                sub?.draw(ctx, x: x + (width - (sub?.width ?? 0)) / 2, baseline: baseline - base.descent - gap - (sub?.ascent ?? 0), color: color)
            }
        }
        let slant = base.width * 0.3
        let width = base.width + max((sup?.width ?? 0) + gap, (sub?.width ?? 0) - slant + gap)
        return MathBox(width: width, ascent: max(base.ascent, sup.map { $0.ascent + $0.descent } ?? 0), descent: base.descent) { ctx, x, baseline, color in
            base.draw(ctx, x: x, baseline: baseline, color: color)
            sup?.draw(ctx, x: x + base.width + gap, baseline: baseline + base.ascent - (sup?.ascent ?? 0), color: color)
            sub?.draw(ctx, x: x + base.width - slant + gap, baseline: baseline - base.descent + (sub?.descent ?? 0), color: color)
        }
    }

    static func glyph(_ text: String, size: CGFloat, italic: Bool = true) -> MathBox {
        let font = italic
            ? NSFontManager.shared.convert(NSFont.systemFont(ofSize: size), toHaveTrait: .italicFontMask)
            : NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        // Without this CoreText draws glyphs black and ignores the fill color set at draw time.
        let attr = NSAttributedString(string: text, attributes: [
            .font: font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ])
        let line = CTLineCreateWithAttributedString(attr)
        var a: CGFloat = 0, d: CGFloat = 0, l: CGFloat = 0
        let w = CGFloat(CTLineGetTypographicBounds(line, &a, &d, &l))
        return MathBox(width: max(w, 1), ascent: a, descent: d) { ctx, x, baseline, color in
            ctx.saveGState()
            ctx.setFillColor(color)
            ctx.textMatrix = CGAffineTransform(scaleX: 1, y: 1)
            ctx.textPosition = CGPoint(x: x, y: baseline)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
    }

    static func hbox(_ children: [MathBox], spacing: CGFloat = 1) -> MathBox {
        let kids = children.isEmpty ? [MathBox.empty()] : children
        let width = kids.reduce(CGFloat(0)) { $0 + $1.width } + spacing * CGFloat(max(0, kids.count - 1))
        let ascent = kids.map(\.ascent).max() ?? 0
        let descent = kids.map(\.descent).max() ?? 0
        return MathBox(width: width, ascent: ascent, descent: descent) { ctx, x, baseline, color in
            var cursor = x
            for child in kids {
                child.draw(ctx, x: cursor, baseline: baseline, color: color)
                cursor += child.width + spacing
            }
        }
    }

    static func fraction(_ num: MathBox, _ den: MathBox, rule: CGFloat) -> MathBox {
        let width = max(num.width, den.width) + 6
        let ascent = num.ascent + num.descent + 3 + rule
        let descent = den.ascent + den.descent + 3
        return MathBox(width: width, ascent: ascent, descent: descent) { ctx, x, baseline, color in
            let ruleY = baseline + rule
            num.draw(ctx, x: x + (width - num.width) / 2, baseline: ruleY + 3 + num.descent, color: color)
            den.draw(ctx, x: x + (width - den.width) / 2, baseline: ruleY - 3 - den.ascent, color: color)
            ctx.saveGState()
            ctx.setStrokeColor(color)
            ctx.setLineWidth(rule)
            ctx.move(to: CGPoint(x: x, y: ruleY))
            ctx.addLine(to: CGPoint(x: x + width, y: ruleY))
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    static func scripts(base: MathBox, sup: MathBox?, sub: MathBox?, scale: CGFloat) -> MathBox {
        let supW = sup?.width ?? 0
        let subW = sub?.width ?? 0
        let width = base.width + max(supW, subW)
        // As far up and down as the scripts are drawn: a guess at it cut a subscript's foot off.
        let ascent = max(base.ascent, sup.map { base.ascent * 0.45 + $0.ascent } ?? 0)
        let descent = max(base.descent, sub.map { base.descent + $0.ascent * 0.55 + $0.descent } ?? 0)
        return MathBox(width: width, ascent: ascent, descent: descent) { ctx, x, baseline, color in
            base.draw(ctx, x: x, baseline: baseline, color: color)
            if let sup {
                let y = baseline + base.ascent * 0.45
                sup.draw(ctx, x: x + base.width + 0.5, baseline: y, color: color)
            }
            if let sub {
                let y = baseline - base.descent - sub.ascent * 0.55
                sub.draw(ctx, x: x + base.width + 0.5, baseline: y, color: color)
            }
            _ = scale
        }
    }

    static func radical(_ body: MathBox, index: MathBox?, rule: CGFloat) -> MathBox {
        let indexW = index?.width ?? 0
        let width = body.width + 10 + indexW
        let ascent = body.ascent + 4
        let descent = body.descent
        return MathBox(width: width, ascent: ascent, descent: descent) { ctx, x, baseline, color in
            ctx.saveGState()
            ctx.setStrokeColor(color)
            ctx.setLineWidth(max(1, rule))
            let left = x + indexW
            let top = baseline + ascent - 1
            let bottom = baseline - descent
            ctx.move(to: CGPoint(x: left + 1, y: baseline))
            ctx.addLine(to: CGPoint(x: left + 4, y: bottom))
            ctx.addLine(to: CGPoint(x: left + 8, y: top))
            ctx.addLine(to: CGPoint(x: left + 10 + body.width, y: top))
            ctx.strokePath()
            ctx.restoreGState()
            body.draw(ctx, x: left + 9, baseline: baseline, color: color)
            if let index {
                index.draw(ctx, x: x, baseline: baseline + ascent * 0.35, color: color)
            }
        }
    }
}

enum MathParser {
    static func layout(_ latex: String, fontSize: CGFloat, display: Bool = false) -> MathBox {
        var tokenizer = Tokenizer(latex: latex)
        let tokens = tokenizer.tokens()
        var parser = Parser(tokens: tokens, size: fontSize, display: display)
        let boxes = parser.parseList(until: nil)
        if boxes.isEmpty { return MathBox.glyph(latex.isEmpty ? "" : latex, size: fontSize * 0.85, italic: false) }
        return MathBox.hbox(boxes, spacing: 0.4)
    }

    struct Token: Equatable {
        enum Kind: Equatable { case text(String), command(String), open, close, sup, sub }
        var kind: Kind
    }

    struct Tokenizer {
        let chars: [Character]
        var i = 0
        init(latex: String) { chars = Array(latex) }
        mutating func tokens() -> [Token] {
            var out: [Token] = []
            while i < chars.count {
                let ch = chars[i]
                if ch.isWhitespace { i += 1; continue }
                if ch == "\\" {
                    i += 1
                    var name = ""
                    if i < chars.count, chars[i].isLetter {
                        while i < chars.count, chars[i].isLetter {
                            name.append(chars[i]); i += 1
                        }
                    } else if i < chars.count {
                        name.append(chars[i]); i += 1
                    }
                    out.append(Token(kind: .command(name)))
                    continue
                }
                if ch == "{" { out.append(Token(kind: .open)); i += 1; continue }
                if ch == "}" { out.append(Token(kind: .close)); i += 1; continue }
                if ch == "^" { out.append(Token(kind: .sup)); i += 1; continue }
                if ch == "_" { out.append(Token(kind: .sub)); i += 1; continue }
                if ch == "&" { i += 1; continue }
                out.append(Token(kind: .text(String(ch))))
                i += 1
            }
            return out
        }
    }

    struct Parser {
        var tokens: [Token]
        var index = 0
        var size: CGFloat
        /// A display formula, where big operators are big and a sum's limits go above and below. Not in its scripts.
        var display = false

        mutating func parseList(until stop: Token.Kind?) -> [MathBox] {
            var boxes: [MathBox] = []
            while index < tokens.count {
                if let stop, tokens[index].kind == stop { break }
                if let box = parseAtom() { boxes.append(box) }
            }
            return boxes
        }

        /// One atom, and its scripts unless it's itself a script: `_0^1` is two scripts, not a 0 with a 1 over it.
        mutating func parseAtom(scripts: Bool = true) -> MathBox? {
            guard index < tokens.count else { return nil }
            let token = tokens[index]
            index += 1
            var base: MathBox
            switch token.kind {
            case .close:
                return nil
            case .open:
                let inner = parseList(until: .close)
                if index < tokens.count, tokens[index].kind == .close { index += 1 }
                base = MathBox.hbox(inner, spacing: 0.3)
            case .sup, .sub:
                base = MathBox.glyph(token.kind == .sup ? "^" : "_", size: size, italic: false)
            case .text(let s):
                base = MathBox.glyph(symbol(s), size: size)
            case .command(let name):
                base = command(name)
            }
            var sup: MathBox?
            var sub: MathBox?
            while scripts, index < tokens.count {
                if tokens[index].kind == .sup, sup == nil {
                    index += 1
                    sup = parseScript()
                    continue
                }
                if tokens[index].kind == .sub, sub == nil {
                    index += 1
                    sub = parseScript()
                    continue
                }
                break
            }
            // In a sentence the sign is small, and its limits are scripts.
            if display, case .command(let name) = token.kind, MathParser.bigOps.contains(name), sup != nil || sub != nil {
                return MathBox.limits(base: base, sup: sup, sub: sub, stacked: !["int", "oint"].contains(name))
            }
            if sup != nil || sub != nil {
                return MathBox.scripts(base: base, sup: sup, sub: sub, scale: size * 0.65)
            }
            return base
        }

        mutating func parseScript() -> MathBox {
            let saved = (size, display)
            size *= 0.62
            display = false
            defer { (size, display) = saved }
            if index < tokens.count, tokens[index].kind == .open {
                index += 1
                let inner = parseList(until: .close)
                if index < tokens.count, tokens[index].kind == .close { index += 1 }
                return MathBox.hbox(inner, spacing: 0.2)
            }
            return parseAtom(scripts: false) ?? MathBox.empty()
        }

        mutating func command(_ name: String) -> MathBox {
            switch name {
            case "frac":
                let num = requiredGroup()
                let den = requiredGroup()
                return MathBox.fraction(num, den, rule: max(0.8, size / 16))
            case "sqrt":
                var indexBox: MathBox?
                if index < tokens.count, case .text(let t) = tokens[index].kind, t == "[" {
                    // skip optional
                }
                if index < tokens.count, tokens[index].kind == .open, peekBracketIndex() {
                    indexBox = optionalBracket()
                }
                return MathBox.radical(requiredGroup(), index: indexBox, rule: max(0.9, size / 14))
            case "text", "mathrm", "operatorname":
                let saved = size
                let group = groupString()
                return MathBox.glyph(group, size: saved * 0.92, italic: false)
            case "mathbf":
                return MathBox.glyph(groupString(), size: size, italic: false)
            case "left", "right", "big", "Big":
                return MathBox.empty()
            default:
                if let mapped = MathParser.symbols[name] {
                    guard MathParser.bigOps.contains(name) else { return MathBox.glyph(mapped, size: size) }
                    // Taller in a display formula, an integral most: the font's is a short one.
                    return MathBox.sign(mapped, size: size * (display ? (["int", "oint"].contains(name) ? 2.1 : 1.6) : 1.35))
                }
                return MathBox.glyph(name, size: size * 0.9, italic: false)
            }
        }

        mutating func requiredGroup() -> MathBox {
            let saved = size
            defer { size = saved }
            guard index < tokens.count else { return MathBox.empty() }
            if tokens[index].kind == .open {
                index += 1
                let inner = parseList(until: .close)
                if index < tokens.count, tokens[index].kind == .close { index += 1 }
                return MathBox.hbox(inner, spacing: 0.3)
            }
            return parseAtom() ?? MathBox.empty()
        }

        mutating func groupString() -> String {
            guard index < tokens.count else { return "" }
            if tokens[index].kind == .open {
                index += 1
                var text = ""
                var depth = 1
                while index < tokens.count, depth > 0 {
                    let token = tokens[index]
                    index += 1
                    switch token.kind {
                    case .open: depth += 1
                    case .close: depth -= 1
                    case .text(let s): if depth > 0 { text += s }
                    case .command(let name): if depth > 0 { text += MathParser.symbols[name] ?? name }
                    case .sup: if depth > 0 { text += "^" }
                    case .sub: if depth > 0 { text += "_" }
                    }
                }
                return text
            }
            if case .text(let s) = tokens[index].kind {
                index += 1
                return s
            }
            return ""
        }

        func peekBracketIndex() -> Bool { false }
        func optionalBracket() -> MathBox? { nil }

        func symbol(_ raw: String) -> String {
            switch raw {
            case "-": return "−"
            case "*": return "∗"
            default: return raw
            }
        }
    }

    static let bigOps: Set<String> = ["sum", "prod", "int", "oint", "bigcup", "bigcap"]

    static let symbols: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε",
        "zeta": "ζ", "eta": "η", "theta": "θ", "iota": "ι", "kappa": "κ", "lambda": "λ",
        "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "rho": "ρ", "sigma": "σ", "tau": "τ",
        "upsilon": "υ", "phi": "φ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π",
        "Sigma": "Σ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "cdot": "·", "times": "×", "div": "÷", "pm": "±", "mp": "∓",
        "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥", "neq": "≠", "ne": "≠",
        "approx": "≈", "equiv": "≡", "sim": "∼",
        "infty": "∞", "partial": "∂", "nabla": "∇", "forall": "∀", "exists": "∃",
        "in": "∈", "notin": "∉", "subset": "⊂", "subseteq": "⊆", "supset": "⊃",
        "cup": "∪", "cap": "∩", "emptyset": "∅", "varnothing": "∅",
        "to": "→", "rightarrow": "→", "leftarrow": "←", "Rightarrow": "⇒", "leftrightarrow": "↔",
        "ldots": "…", "cdots": "⋯", "dots": "…",
        "sum": "∑", "prod": "∏", "int": "∫", "oint": "∮",
        "quad": "  ", "qquad": "    ", ",": " ", ";": " ", ":": " ", "!": "",
        "langle": "⟨", "rangle": "⟩", "lfloor": "⌊", "rfloor": "⌋", "lceil": "⌈", "rceil": "⌉",
        "hat": "^", "bar": "¯", "overline": "",
        "{": "{", "}": "}", "%": "%"
    ]
}
#endif
