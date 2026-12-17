#!/usr/bin/env python3
"""Writes Hashbrown's themes from Plannotator's.

    scripts/themes.py <plannotator checkout> <unpacked @shikijs/themes package>

Reads, from the Plannotator checkout (https://github.com/backnotprop/plannotator, MIT or Apache-2.0):
  packages/ui/themes/*.css       each theme's colours, as tokens (--background, --primary, ...)
  packages/ui/utils/themeRegistry.ts   each theme's name, and whether it has a dark look, a light one or both
  packages/ui/utils/syntaxTheme.ts     which highlighter theme colours code in each
and from @shikijs/themes (MIT), the code colours of those highlighter themes; and Sparkle's licence, from the
copy scripts/sparkle.sh fetches; and the agents' icons' licence, Resources/AgentIcons/LICENSE.

Writes:
  Sources/HashbrownCore/ThemeList.swift   the themes, as calls to HBTheme.make
  ACKNOWLEDGEMENTS.md                     the notices, each theme's credit, Sparkle's and the agents' icons' licences

Nothing here is typed by hand: to change a theme, change what this reads and run it again.

How a theme's tokens become a page (HBTheme.make does the rest, and lifts any text colour that reads
below 4.5:1 on the page or on code):
  paper       --background            ink        --foreground
  muted       --muted-foreground      accent     --primary (links, the caret, quote bars, the selection)
  accentInk   --primary-foreground    second     --accent
  focus       --focus-highlight, or --ring where a theme names none (the find highlight too)
  code        --code-bg               line       --border (rules and table lines)
  header      --muted (a table's header row)        node  --card (a diagram's boxes)
  callouts    note --accent, tip --success, important --primary, warning --warning, caution --destructive
  code text   keyword, string, number, comment and type from the highlighter theme Plannotator pairs
              with the theme, where it pairs one; otherwise --primary, --success, --warning,
              --muted-foreground and --accent.
A colour with some transparency is laid over the page first.
"""
import json
import math
import pathlib
import re
import subprocess
import sys

TOKENS = ['background', 'foreground', 'muted-foreground', 'primary', 'primary-foreground', 'accent', 'focus-highlight',
          'code-bg', 'border', 'muted', 'card', 'success', 'warning', 'destructive']

# Ids Hashbrown's settings held before these themes, and what they are now.
RENAMED = {
    'github-light': 'github', 'catppuccin-latte': 'catppuccin', 'solarized-light': 'solarized',
    'catppuccin-mocha': 'catppuccin', 'solarized-dark': 'solarized', 'gruvbox-dark': 'gruvbox',
    'github-dark': 'github', 'monokai': 'monokai-pro',
}
# What a new install shows: the nearest to the Paper and Dracula it showed before (see nearest_to_paper()).
DEFAULT_DARK = 'dracula'
PAPER = {'background': (0xFB, 0xF7, 0xEF), 'foreground': (0x2A, 0x21, 0x18), 'primary': (0xA3, 0x5A, 0x16)}


def fail(message):
    sys.exit('themes.py: ' + message)


# --- colours -----------------------------------------------------------------------------------------

def oklch_to_srgb(l, c, h):
    a, b = c * math.cos(math.radians(h)), c * math.sin(math.radians(h))
    l_, m_, s_ = l + 0.3963377774 * a + 0.2158037573 * b, l - 0.1055613458 * a - 0.0638541728 * b, l - 0.0894841775 * a - 1.2914855480 * b
    l3, m3, s3 = l_ ** 3, m_ ** 3, s_ ** 3
    linear = (4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3,
              -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3,
              -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076147010 * s3)

    def gamma(v):
        v = min(max(v, 0.0), 1.0)
        return 12.92 * v if v <= 0.0031308 else 1.055 * v ** (1 / 2.4) - 0.055
    return tuple(gamma(v) * 255 for v in linear)


def hsl_to_srgb(h, s, l):
    def channel(n):
        k = (n + h / 30) % 12
        return l - s * min(l, 1 - l) * max(-1, min(k - 3, 9 - k, 1))
    return tuple(channel(n) * 255 for n in (0, 8, 4))


def number(text, percent_of=1.0):
    return float(text[:-1]) / 100 * percent_of if text.endswith('%') else float(text)


def parse_color(text):
    """(r, g, b, alpha) with channels 0 to 255 and alpha 0 to 1, or None if `text` isn't a colour this reads."""
    text = text.strip().lower()
    if re.fullmatch(r'#[0-9a-f]{3,8}', text) and len(text) in (4, 5, 7, 9):
        digits = text[1:]
        if len(digits) in (3, 4):
            digits = ''.join(d * 2 for d in digits)
        values = [int(digits[i:i + 2], 16) for i in range(0, len(digits), 2)]
        return (*values[:3], values[3] / 255 if len(values) == 4 else 1.0)
    match = re.fullmatch(r'(rgba?|hsla?|oklch)\(([^()]*)\)', text)
    if not match:
        return None
    kind, inside = match.group(1), match.group(2)
    main, _, alpha_text = inside.partition('/')
    parts = [p for p in re.split(r'[\s,]+', main.strip()) if p]
    alpha = number(alpha_text.strip()) if alpha_text.strip() else 1.0
    if kind.startswith('rgb') and len(parts) == 4:
        alpha, parts = number(parts[3]), parts[:3]
    if len(parts) != 3:
        return None
    try:
        if kind.startswith('rgb'):
            rgb = tuple(number(p, 255) for p in parts)
        elif kind.startswith('hsl'):
            rgb = hsl_to_srgb(float(parts[0].replace('deg', '')), number(parts[1]), number(parts[2]))
        else:
            rgb = oklch_to_srgb(number(parts[0]), number(parts[1], 0.4), float(parts[2].replace('deg', '')))
    except ValueError:
        return None
    return (*rgb, alpha)


def over(color, backdrop):
    """`color` laid over an opaque backdrop: an opaque (r, g, b) of whole numbers."""
    r, g, b, alpha = color
    return tuple(round(c * alpha + back * (1 - alpha)) for c, back in zip((r, g, b), backdrop))


def swift_hex(rgb):
    return '0x%02X%02X%02X' % rgb


# --- Plannotator --------------------------------------------------------------------------------------

def read_registry(text):
    """[(id, name, 'both' | 'dark-only' | 'light-only')] in the registry's order."""
    themes = []
    pattern = re.compile(r"""id:\s*'([^']+)',\s*name:\s*(?:'((?:[^'\\]|\\.)*)'|"((?:[^"\\]|\\.)*)"),\s*builtIn:\s*true,\s*modeSupport:\s*'([^']+)'""")
    for ident, single, double, modes in pattern.findall(text):
        name = (single or double).replace("\\'", "'")
        if modes not in ('both', 'dark-only', 'light-only'):
            fail(f'{ident}: a mode this doesn\'t know, {modes}')
        themes.append((ident, name, modes))
    return themes


def read_css(text, ident):
    """({token: value} for the dark look, {token: value} for the light one, the credit comment or '')."""
    credit = ''
    first = re.match(r'\s*/\*(.*?)\*/', text, re.S)
    if first:
        # The comment as written, without the stars that lead its lines.
        credit = '\n'.join(re.sub(r'^\s*\*\s?', '', line).rstrip() for line in first.group(1).strip().splitlines()).strip()
    body = re.sub(r'/\*.*?\*/', '', text, flags=re.S)
    dark, light = {}, {}
    for selectors, block in re.findall(r'([^{}]+)\{([^{}]*)\}', body):
        names = [s.strip() for s in selectors.split(',')]
        values = dict(re.findall(r'--([a-z0-9-]+)\s*:\s*([^;]+);', block))
        if f'.theme-{ident}' in names:
            dark.update(values)
        if f'.theme-{ident}.light' in names:
            light.update(values)
    # The light class sits on the same element as the theme's own, so it starts from the dark values.
    return dark, {**dark, **light}, credit


def read_syntax_map(text):
    """{id: {'dark': name or None, 'light': name or None}}"""
    found = {}
    for ident, dark, light in re.findall(r"'([a-z0-9-]+)':\s*\{\s*dark:\s*('[^']+'|null),\s*light:\s*('[^']+'|null)\s*\}", text):
        found[ident] = {'dark': dark.strip("'") if dark != 'null' else None, 'light': light.strip("'") if light != 'null' else None}
    return found


# --- the highlighter's themes -------------------------------------------------------------------------

# What Hashbrown colours in code, and the TextMate scopes that stand for each, most telling first.
SCOPES = {
    'keyword': ['keyword.control', 'keyword', 'storage.type', 'storage'],
    'string': ['string.quoted.double', 'string.quoted', 'string'],
    'number': ['constant.numeric', 'constant.language', 'constant'],
    'comment': ['comment.line', 'comment'],
    'type': ['entity.name.type', 'support.type', 'entity.name.class', 'support.class', 'entity.name.function'],
}


def read_shiki(path):
    text = path.read_text()
    match = re.search(r'JSON\.parse\(("(?:[^"\\]|\\.)*")\)', text, re.S)
    if not match:
        fail(f'{path.name}: not the shape a highlighter theme has')
    return json.loads(json.loads(match.group(1)))


def code_colors(theme):
    """{kind: (r, g, b, alpha)} for the kinds the highlighter theme has a colour for."""
    rules = []
    for rule in theme.get('tokenColors', []):
        color = parse_color(rule.get('settings', {}).get('foreground', '') or '')
        scopes = rule.get('scope', [])
        if isinstance(scopes, str):
            scopes = scopes.split(',')
        if color:
            # Only a plain scope. A selector such as "source.css string" colours strings in one language,
            # which says nothing of strings in general.
            rules.append(([s.strip() for s in scopes if len(s.split()) == 1], color))
    found = {}
    for kind, wanted in SCOPES.items():
        for scope in wanted:
            best = None
            for selectors, color in rules:
                for selector in selectors:
                    if scope == selector or scope.startswith(selector + '.'):
                        if best is None or len(selector) >= best[0]:
                            best = (len(selector), color)
            if best:
                found[kind] = best[1]
                break
    return found


# --- writing ------------------------------------------------------------------------------------------

def palette(tokens, ident, mode):
    colors = {}
    for token in TOKENS:
        value = tokens.get(token)
        if value is None and token == 'focus-highlight':
            # Two themes name no highlight of their own: the colour of their focus ring stands in.
            value = tokens.get('ring')
        if value is None:
            fail(f'{ident} ({mode}): no --{token}')
        color = parse_color(value)
        if color is None:
            fail(f'{ident} ({mode}): --{token} is "{value}", which this can\'t read as a colour')
        colors[token] = color
    page = over(colors['background'], (255, 255, 255) if mode == 'light' else (0, 0, 0))
    return {token: over(color, page) for token, color in colors.items()}, page


def distance(a, b):
    return math.sqrt(sum((x - y) ** 2 for x, y in zip(a, b)))


def main():
    if len(sys.argv) != 3:
        fail('usage: scripts/themes.py <plannotator checkout> <unpacked @shikijs/themes package>')
    root = pathlib.Path(__file__).resolve().parent.parent
    plannotator, shiki = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    ui = plannotator / 'packages/ui'
    commit = subprocess.run(['git', '-C', str(plannotator), 'rev-parse', 'HEAD'], capture_output=True, text=True).stdout.strip() or 'unknown'
    shiki_version = json.loads((shiki / 'package.json').read_text())['version']
    registry = read_registry((ui / 'utils/themeRegistry.ts').read_text())
    syntax = read_syntax_map((ui / 'utils/syntaxTheme.ts').read_text())
    files = sorted(p.stem for p in (ui / 'themes').glob('*.css'))
    if sorted(ident for ident, _, _ in registry) != files:
        fail(f'the registry and the theme files disagree: {sorted(set(files) ^ set(i for i, _, _ in registry))}')

    themes, credits, lifted_from = [], [], {}
    for ident, name, modes in registry:
        dark, light, credit = read_css((ui / 'themes' / f'{ident}.css').read_text(), ident)
        credits.append((name, credit))
        for mode, tokens in (('dark', dark), ('light', light)):
            if modes == f'{"light" if mode == "dark" else "dark"}-only':
                continue
            colors, page = palette(tokens, ident, mode)
            code = {}
            highlighter = (syntax.get(ident) or {}).get(mode)
            if highlighter:
                path = shiki / 'dist' / f'{highlighter}.mjs'
                if path.exists():
                    code = {kind: over(color, colors['code-bg']) for kind, color in code_colors(read_shiki(path)).items()}
                    lifted_from[(ident, mode)] = highlighter
            themes.append({
                'id': ident, 'name': name, 'dark': mode == 'dark', 'colors': colors,
                'keyword': code.get('keyword', colors['primary']), 'string': code.get('string', colors['success']),
                'number': code.get('number', colors['warning']), 'comment': code.get('comment', colors['muted-foreground']),
                'type': code.get('type', colors['accent']), 'highlighter': highlighter if (ident, mode) in lifted_from else None,
            })

    lights = [t for t in themes if not t['dark']]
    default_light = min(lights, key=lambda t: 2 * distance(t['colors']['background'], PAPER['background'])
                        + distance(t['colors']['foreground'], PAPER['foreground']) + distance(t['colors']['primary'], PAPER['primary']))['id']
    if not any(t['id'] == DEFAULT_DARK and t['dark'] for t in themes):
        fail(f'no dark {DEFAULT_DARK} to be the default')

    def order(theme):
        default = theme['id'] == (DEFAULT_DARK if theme['dark'] else default_light)
        return (theme['dark'], not default, theme['name'].lower())
    themes.sort(key=order)

    lines = [
        '// Written by scripts/themes.py. Don\'t edit: change what it reads and run it again.',
        f'// From Plannotator\'s themes (github.com/backnotprop/plannotator at {commit}, MIT or Apache-2.0)',
        f'// and, for code, the highlighter themes it pairs them with (@shikijs/themes {shiki_version}, MIT).',
        '// See ACKNOWLEDGEMENTS.md for the notices and each theme\'s credit.',
        '#if canImport(AppKit)',
        'import AppKit',
        '',
        'extension HBTheme {',
        '    /// What a new install shows on a light page and on a dark one.',
        f'    public static let defaultLightID = "{default_light}"',
        f'    public static let defaultDarkID = "{DEFAULT_DARK}"',
        '',
        '    /// The ids settings held before these themes, and the theme each is now.',
        '    static let renamed: [String: String] = [',
        f'        "paper": "{default_light}",',
        *[f'        "{old}": "{new}",' for old, new in RENAMED.items()],
        '    ]',
        '',
        '    /// Every theme: the light ones, then the dark ones, each list with its default first and the rest by name.',
        '    /// A theme with a light look and a dark one is in both, under one id.',
        '    public static let all: [HBTheme] = [',
    ]
    for theme in themes:
        c = theme['colors']
        callouts = ', '.join(swift_hex(c[t]) for t in ('accent', 'success', 'primary', 'warning', 'destructive'))
        name = theme['name'].replace('\\', '\\\\').replace('"', '\\"')
        lines.append(
            f'        make("{theme["id"]}", "{name}", dark: {"true" if theme["dark"] else "false"}, paper: {swift_hex(c["background"])}, '
            f'ink: {swift_hex(c["foreground"])}, muted: {swift_hex(c["muted-foreground"])}, accent: {swift_hex(c["primary"])}, '
            f'code: {swift_hex(c["code-bg"])}, line: {swift_hex(c["border"])}, link: {swift_hex(c["primary"])}, find: {swift_hex(c["focus-highlight"])}, '
            f'keyword: {swift_hex(theme["keyword"])}, string: {swift_hex(theme["string"])}, number: {swift_hex(theme["number"])}, '
            f'node: {swift_hex(c["card"])}, callouts: [{callouts}], comment: {swift_hex(theme["comment"])}, type: {swift_hex(theme["type"])}, '
            f'header: {swift_hex(c["muted"])}, accentInk: {swift_hex(c["primary-foreground"])}, second: {swift_hex(c["accent"])}, '
            f'focus: {swift_hex(c["focus-highlight"])}),')
    lines += ['    ]', '}', '#endif', '']
    (root / 'Sources/HashbrownCore/ThemeList.swift').write_text('\n'.join(lines))

    mit = (plannotator / 'LICENSE-MIT').read_text().strip()
    shiki_license = (shiki / 'LICENSE').read_text().strip()
    notes = [
        '# Acknowledgements',
        '',
        '<!-- Written by scripts/themes.py. Don\'t edit: change what it reads and run it again. -->',
        '',
        '## Themes',
        '',
        f'Hashbrown\'s {len(set(t["id"] for t in themes))} themes are [Plannotator](https://github.com/backnotprop/plannotator)\'s, '
        f'taken from its source at `{commit[:9]}` and used under its MIT licence. Counting a theme\'s light and dark '
        f'looks apart there are {len(themes)}, and in {len(lifted_from)} of those the colours of code come from the '
        f'highlighter themes Plannotator pairs them with, from '
        f'[Shiki](https://github.com/shikijs/shiki) (`@shikijs/themes` {shiki_version}, MIT). Hashbrown lifts a text colour '
        'that reads below 4.5:1 on its page until it does.',
        '',
        '### Plannotator',
        '',
        '```text',
        mit,
        '```',
        '',
        '### Shiki',
        '',
        '```text',
        shiki_license,
        '```',
        '',
        '### Each theme, as Plannotator credits it',
        '',
        'The first line of the note at the top of each theme\'s file. A theme without one is Plannotator\'s own.',
        '',
        '| Theme | Credit |',
        '|---|---|',
        *[f'| {name} | {credit.splitlines()[0].replace("|", "/") if credit else "Plannotator"} |' for name, credit in credits],
        '',
    ]
    # A note that carries a licence or a copyright of its own is kept whole.
    for name, credit in credits:
        if re.search(r'copyright|licen[sc]e', credit, re.I):
            notes += [f'### {name}: the note in its file, in full', '', '```text', credit, '```', '']
    # Sparkle, the updater, ships inside the app with its own notices.
    sparkle = pathlib.Path(subprocess.run([str(root / 'scripts/sparkle.sh')], capture_output=True, text=True, check=True).stdout.strip())
    notes += [
        '## Sparkle',
        '',
        f'Hashbrown updates itself with [Sparkle](https://sparkle-project.org) {sparkle.name.removeprefix("Sparkle-")}, '
        'which is inside the app, used under its licence:',
        '',
        '```text',
        (sparkle / 'LICENSE').read_text().strip(),
        '```',
        '',
    ]
    # The agents' marks on the tabs of files they sent: LobeHub Icons, copied into Resources/AgentIcons.
    notes += [
        '## Agent icons',
        '',
        'The marks of the coding agents on the tabs of files they open (Claude Code, OpenAI, Gemini, Grok) are from '
        '[LobeHub Icons](https://github.com/lobehub/lobe-icons), used under its licence:',
        '',
        '```text',
        (root / 'Resources/AgentIcons/LICENSE').read_text().strip(),
        '```',
        '',
    ]
    (root / 'ACKNOWLEDGEMENTS.md').write_text('\n'.join(notes))

    print(f'{len(themes)} themes ({len(lights)} light, {len(themes) - len(lights)} dark) from {len(registry)} of Plannotator\'s, at {commit[:9]}')
    print(f'defaults: light {default_light}, dark {DEFAULT_DARK}')
    print(f'code colours from a highlighter theme: {len(lifted_from)}; from the theme\'s own tokens: {len(themes) - len(lifted_from)}')


if __name__ == '__main__':
    main()
