<p align="center"><img src="Resources/AppIcon.png" alt="Hashbrown app icon" width="144"></p>

<h1 align="center">Hashbrown</h1>

<p align="center">A native macOS app for reading and editing Markdown in the same window.</p>

<p align="center">Keep folders of Markdown in one workspace, and see changes as files are saved.</p>

<p align="center">
  <a href="#install"><strong>Install</strong></a> ·
  <a href="docs/features.md"><strong>All features</strong></a> ·
  <a href="https://tommyent.github.io/hashbrown/themes.html"><strong>Custom themes</strong></a> ·
  <a href="docs/README.md"><strong>Docs</strong></a>
</p>

<p align="center"><a href="docs/screenshots/workspace.png"><img src="docs/screenshots/workspace.png" alt="The Studio Notes workspace with Markdown beside the formatted field guide" width="960"></a></p>

## Features

Click a picture to see it full size.

<table>
  <tr>
    <td width="50%"><a href="docs/screenshots/reading-light.png"><img src="docs/screenshots/reading-light.png" alt="A field guide with a checklist, tip, table, flowchart and code in light mode" width="100%"></a><br><b>Light mode</b></td>
    <td width="50%"><a href="docs/screenshots/reading-dark.png"><img src="docs/screenshots/reading-dark.png" alt="The same field guide in dark mode" width="100%"></a><br><b>Dark mode</b></td>
  </tr>
  <tr>
    <td align="center"><a href="docs/screenshots/appearance.png"><img src="docs/screenshots/appearance.png" alt="Appearance settings with page previews and theme swatches" width="80%"></a><br><b>Appearance</b></td>
    <td align="center"><a href="docs/screenshots/typography.png"><img src="docs/screenshots/typography.png" alt="Typography settings with separate fonts for the sidebar and tabs, page text and code" width="80%"></a><br><b>Typography</b></td>
  </tr>
  <tr>
    <td colspan="2"><a href="docs/screenshots/chat.png"><img src="docs/screenshots/chat.png" alt="The From agents window with a review from an agent and a chat about it beside the page" width="100%"></a><br><b>Chat with an agent</b></td>
  </tr>
</table>

- **Workspaces.** Browse and search a sidebar that follows file changes, including Markdown files Git skips. A workspace can also include JSON or HTML. Create, switch, save, rename, or delete workspaces from the menu at the top of the sidebar or the start window. Pin a file, including one outside the workspace folders, with right-click → Pin or File → Pin This File. Create files from the sidebar (`+` or a folder’s menu), blank or from your own Markdown templates under New from Template. A new file opens in a new tab when the current tab already holds a page. Reopen a closed file tab with File → Reopen Closed Tab (`⇧⌘T`).
- **Tabs.** Switch tabs with ⌥⌘← and ⌥⌘→, or press ⌘1 through ⌘9 to jump to a tab by position. Right-click a tab in the top bar or sidebar and choose Rename Tab… to rename its file. For an untitled tab, choose where to save it.
- **Edit on the page.** Use Markdown shortcuts, a format bar, or `/` to insert blocks. In code blocks and callouts, Shift-Return adds a line and Escape moves below the block. Type `@` at the start of a word to link a heading on this page, a Markdown file in the window’s folders, or a Markdown file beside this one. If no file has that name, create one beside this page and link to it. Insert a table of contents with `/toc`. Drag the corner of a picture with a blank line above and below it to resize it. Saving keeps the Markdown you did not change.
- **Open file paths.** Hold ⌘ over a path on the page, such as `notes/plan.md:120`, and click to open it. A Markdown file opens in a new tab at that line, or its tab comes forward if it’s already open. Scripts and executables are shown in Finder.
- **Comments.** Select words and choose Comment… (`⇧⌘M`) to leave a note on them, kept hidden in the file. Coding agents can read and answer comments with `hashbrown comments`.
- **Work with agents.** Files that coding agents open come to one window, grouped by who sent them. If you use the Rex terminal, write to an agent about the page and read its answers beside it. [Chat with an agent](docs/features.md#chat-with-an-agent)
- **Diagrams.** Mermaid flowcharts, pie charts, sequence, state and class diagrams, and Gantt charts are drawn on the page and in PDFs.
- **Spelling while you edit.** Choose Edit → Review Spelling to see suggestions beside the page. Select a word to find it, then accept a correction or dismiss just that occurrence. Right-click an underlined word for suggestions, including in tables and callouts. Edit → Spelling and Grammar holds the system panel (Command-colon), the next misspelling (Command-semicolon), and the switch. Checking starts on. Nothing is autocorrected.
- **Word count.** View → Document Statistics (`⌥⌘I`) counts words, characters, and reading time for the page and the selection. View → Show Word Count keeps a count in the bottom corner of the page. The count starts off. Hashbrown counts words on large pages in the background.
- **Command palette (`⇧⌘P`).** Type `font` to change the page, code, sidebar and tabs, or an individual heading level. Search for text size, line spacing or reading width to adjust the page. Change Theme previews each theme on the front page as you move through the list. Jump to headings (`⌃⌘O`), open recent files and search the window’s folders. Create a note from a template, pin a file, copy a passage as Markdown or switch workspaces without closing your tabs.
- **Themes.** Choose a theme in Settings → Appearance. There are 55 themes. Counting light mode and dark mode separately, there are 83 looks. Match System follows the Mac and uses the themes you chose for light mode and dark mode. View → Theme lists the ones you used last. Print and PDF use Solar Dusk, the default for light mode. Choose Custom Themes → Open Theme Guide in Appearance to edit the example right in Hashbrown. The [theme guide](https://tommyent.github.io/hashbrown/themes.html), [offline guide](docs/themes.md) and [Harbor.json](docs/Harbor.json) explain the format. Coding agents can use `hashbrown theme guide`, `hashbrown theme example` and `hashbrown theme check` from the bundled command.
- **Check links.** Edit → Check Links… (`⌃⌘L`) finds links that lead nowhere, on this page and in the Markdown files it links to. Click one to open its note with the link marked.
- **Connect notes.** Type `[[Page]]` to link to a note. Choose **Show Backlinks** to find notes that link to the open page. [Wiki links and backlinks](docs/features.md#wiki-links-and-backlinks)
- **Review a folder.** Choose **Review This Folder** in the command palette to step through Markdown files, mark saved files reviewed and see how many remain. [Folder review shortcuts](docs/features.md#review-a-folder)
- **Review changes.** See Git changes in the margin and compare the page with a committed version. Files saved by another app reload when the window has no unsaved edits. A coding agent saving the file is one way that happens. A Markdown file with no committed version keeps a local history: choose View → Local History to compare or restore a saved version.
- **Print, export, and the command line.** Print a page, save a PDF, or export Markdown as a standalone HTML page. The `hashbrown` command opens files, checks links, lists headings and saved workspaces, and exports PDF and HTML files.

[See every feature](docs/features.md).

## Install

[Download the latest DMG from GitHub Releases](https://github.com/tommyent/hashbrown/releases/latest/download/Hashbrown.dmg). Open the disk image, drag Hashbrown to Applications, and open it from there.

macOS 14.0 or later, Apple silicon

Hashbrown still includes its Quick Look extension, which is no longer maintained. If Finder shows Apple’s Markdown preview, open the file in Hashbrown to see images stored beside it.

Hashbrown is free, including editing.

## Docs

[Features](docs/features.md) · [Command line](docs/command-line.md) · [Custom themes](https://tommyent.github.io/hashbrown/themes.html) · [Privacy](docs/privacy.md)

## Credits

Hashbrown uses themes from Plannotator, syntax colors from Shiki, and Sparkle for software updates. See [Acknowledgements](ACKNOWLEDGEMENTS.md) for credits and license notices.
