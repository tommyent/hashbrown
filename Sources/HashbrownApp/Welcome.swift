import AppKit

enum WelcomeDocument {
    static let text = """
    # Welcome to Hashbrown

    Hashbrown is a native Markdown reader and editor for the Mac. Open a `.md` file and it is served the way you wrote it: headings, tables, code, callouts, math, and diagrams. No browser view. No account.

    Hashbrown is free, editing included: click Edit in the toolbar, or press ⌘E.

    ## What you can do

    - Read Markdown, Quarto `.qmd`, plain text, JSON, HTML, YAML, CSV, and source files
    - Pinch to zoom around the pointer, or press ⌘0 to come back
    - Press ⌘F and step through every match with ⌘G
    - Press ⌘R to put the Markdown beside the page
    - Press ⌘P to print, or ⇧⌘E to export a PDF. Print and PDF use Solar Dusk, and pages break between lines and table rows
    - View › Document Statistics (⌥⌘I) counts words, characters, and reading time. View › Show Word Count keeps a count in the bottom corner, and starts off
    - While you edit, misspelled words on the page, in tables, and in callouts are underlined. Nothing is autocorrected. Checking starts on
    - Press ⇧⌘P for the command palette: commands, headings (⌃⌘O), recent files, and Markdown files in the window's folders
    - Pick a theme in Settings › Appearance. There are 55 built-in themes with 83 looks. Match System follows the Mac
    - In Appearance, choose Custom Themes › Open Theme Guide. Edit the example on the page and use Apply Theme from Page in the palette. For a coding agent, the bundled `hashbrown theme guide` command prints the same [guide](https://tommyent.github.io/hashbrown/themes.html) offline.
    - In a Git folder, the margin marks what changed since the last commit. View › Version History lists committed versions, and ⌃⌘D compares the selected one line by line

    ### A task list

    - [x] Crisp the potatoes
    - [ ] Butter the pan
    - [ ] Eat at the keyboard

    > [!TIP] Local images
    > A picture next to the file, like `./images/patty.png`, shows up in the page.

    > [!WARNING] Wide tables scroll sideways
    > The rest of the page stays put.

    | Action | Shortcut |
    | --- | --- |
    | Zoom in | ⌘+ |
    | Zoom out | ⌘− |
    | Actual size | ⌘0 |
    | Find | ⌘F |
    | Markdown beside the page | ⌘R |
    | New tab | ⌘T |
    | Export PDF | ⇧⌘E |

    ```swift
    let breakfast = "hashbrown"
    print(breakfast)
    ```

    Inline math sits in the sentence, $E = mc^2$, and a formula on its own line is a little larger.

    $$
    \\frac{a}{b} + \\sqrt{x}
    $$

    ```mermaid
    flowchart LR
      MD[".md file"] --> HB((Hashbrown))
      HB --> H[Headings]
      HB --> T[Tables]
      HB --> M[Math]
      HB --> D[Diagrams]
    ```

    https://example.com is a link without extra syntax, and so is ada@example.com.

    ---

    While you're editing, select a sentence and the format bar offers bold, italic, code, a link, and headings (⌘B, ⌘I, ⌘K). Type `#` and a space for a heading, `-` for a list, or `/` on an empty line for a table, a picture, or a callout. Type `@` at the start of a word to link a heading on this page, a Markdown file in the window's folders, or a Markdown file beside this one. Drop a picture or a file onto the page. Click a task box to tick it. Click a table cell and press Tab. Click a diagram or an HTML block, change the source, and press ⌘↩. Format › Edit HTML opens an HTML block's source.
    """
}

/// Help → Hashbrown Help (B8.6): every menu command with a keyboard shortcut, menu by menu, read from the menus as
/// they are when it's opened, so it says what the app does now. The welcome page has the longer tour.
enum HelpDocument {
    static func text(menu: NSMenu? = NSApp.mainMenu) -> String {
        var sections: [String] = []
        for top in menu?.items ?? [] {
            guard let submenu = top.submenu else { continue }
            var rows: [(String, String)] = []
            func collect(_ menu: NSMenu, prefix: String) {
                for item in menu.items where !item.isSeparatorItem && !item.isHidden {
                    if let inner = item.submenu { collect(inner, prefix: prefix + item.title + " › ") }
                    guard !item.keyEquivalent.isEmpty else { continue }
                    rows.append((shortcut(item), (prefix + item.title).replacingOccurrences(of: "|", with: "\\|")))
                }
            }
            collect(submenu, prefix: "")
            guard !rows.isEmpty else { continue }
            let title = top.title.isEmpty ? submenu.title : top.title
            sections.append("## \(title)\n\n| Keys | Command |\n| --- | --- |\n" + rows.map { "| \($0.0) | \($0.1) |" }.joined(separator: "\n"))
        }
        return """
        # Hashbrown Help

        Every command with a keyboard shortcut, menu by menu. Hashbrown → Welcome to Hashbrown is the longer tour, and the `hashbrown` command is under Settings → Command Line.

        While editing Markdown on the page, type `**bold**` to make **bold** text. Type `\\**bold**` to keep the asterisks.

        """ + sections.joined(separator: "\n\n") + "\n"
    }

    /// The keys as the menu shows them: ⌃⌥⇧⌘, then the key.
    static func shortcut(_ item: NSMenuItem) -> String {
        let flags = item.keyEquivalentModifierMask
        var keys = ""
        if flags.contains(.control) { keys += "⌃" }
        if flags.contains(.option) { keys += "⌥" }
        let key = item.keyEquivalent
        // A capital letter is the letter with Shift.
        if flags.contains(.shift) || (key.count == 1 && key != key.lowercased()) { keys += "⇧" }
        if flags.contains(.command) { keys += "⌘" }
        let names: [String: String] = ["\r": "↩", "\u{1b}": "⎋", "\t": "⇥", " ": "Space", "\u{8}": "⌫", "\u{7f}": "⌫",
                                       String(UnicodeScalar(NSUpArrowFunctionKey)!): "↑", String(UnicodeScalar(NSDownArrowFunctionKey)!): "↓",
                                       String(UnicodeScalar(NSLeftArrowFunctionKey)!): "←", String(UnicodeScalar(NSRightArrowFunctionKey)!): "→"]
        return keys + (names[key] ?? key.uppercased())
    }
}
