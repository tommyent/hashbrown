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

enum ChangelogText {
    static let body = """
    # What’s new in Hashbrown 1.0

    ## Reading

    Read and edit for free. Hashbrown opens Markdown, Quarto, JSON, HTML, YAML, CSV and plain text. It displays syntax colors, tables, task lists, callouts, local images, LaTeX and Mermaid. The Quick Look extension is still included but no longer maintained. Settings › Quick Look shows its status. Pinch zoom stays centered on the pointer. Find highlights every match. Print and PDF use Solar Dusk, the default light theme. They keep headings with the next line and break tables between rows. View → Document Statistics (⌥⌘I) counts words, characters, and reading time for the page and the selection. View → Show Word Count keeps a count in the bottom corner of the page, and starts off.

    ## Editing

    Edit directly on the page or work in Markdown beside it. The format bar and Format menu let you change text, tasks, tables, diagrams and HTML blocks. While you edit, misspelled words on the page, in tables, and in callouts are underlined. Suggestions are on the right-click menu, and nothing is autocorrected. Edit → Spelling and Grammar holds the panel (⌘:), the next misspelling (⌘;), and Check Spelling While Typing, which starts on. Saving changes only what you edited. The rest of the file keeps its exact text, spacing and line endings.

    ## Folders and workspaces

    Add a folder to a window's sidebar (⇧⌘O) to browse its Markdown files. Click a file to switch to its tab or open it beside the current one. A blank Untitled tab takes the file unless you ⌘-click. The sidebar lists every Markdown file in the folder, the ones Git ignores too, and follows changes as they happen. Right-click a folder you don't want there (build output, a vendor's copies) and choose Hide Folder. File → Hidden Folders shows it again. File → Include JSON Files and File → Include HTML Files, or the menu beside the sidebar's search field, list those files too. JSON opens to read, set out neatly. HTML files open read-only, so their source stays as written. A file opened on its own offers its folder for the sidebar. Search the sidebar (⌥⌘F) by folder, then file name, or inside the files (⇧⌘F): each line that matches, under its file, opens the file there. Save a window's folders as a workspace and open it again from the File or Dock menu. Hashbrown opens on its start page: New Document, Open File, Open Folder, a place to drop files, and your recent files, folders and saved workspaces. The command palette (⇧⌘P) has the commands, the headings (⌃⌘O), every theme to try on the front page as you move through the list, your recent files, and the Markdown files in the window's folders.

    ## Writing

    Type Markdown's own markers (`#`, `-`, `1.`, `[]`, `>`) and they become headings, lists, tasks and quotes. Insert pictures, tables, code blocks, diagrams, formulas and callouts from the edit bar or by typing `/`. Drop pictures, files and web addresses onto the page. Link to other Markdown files in your folders with ⌘K, or type `@` at the start of a word to link a heading on this page, a Markdown file in the window's folders, or a Markdown file beside this one. Click an HTML block, or choose Format → Edit HTML, to edit its source. ⌘↩ applies it. Tables grow rows as well as columns.

    ## Reviewing changes

    Broken links are underlined as you write, and Check Links (⌃⌘L) lists them. In a Git folder the margin marks what changed since the last commit. View → Version History lists committed versions, and View → Compare with Selected Version (⌃⌘D) shows the selected version line by line. The `hashbrown` command does the same checks for scripts and coding agents.

    ## Appearance and settings

    Settings › Appearance has 55 themes, with light and dark looks (83 in all). Dracula and Synthwave '84 are among them. View › Theme lists the ones you used last, and Match System follows the Mac. Settings let you choose which light and dark theme to use, leave room under the last line, choose which Quick Look types are rendered, and repair the Finder extension. Documents reload when the file changes on disk. Files over about 4 MB skip syntax colors. Minified JSON is still pretty-printed.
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
