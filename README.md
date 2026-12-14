<p align="center"><img src="Resources/AppIcon.png" alt="Hashbrown app icon" width="144"></p>

<h1 align="center">Hashbrown</h1>

<p align="center">A native macOS app for reading and editing Markdown in the same window.</p>

<p align="center">Keep folders of Markdown written by coding agents in one workspace, and see their changes as they save.</p>

<p align="center">
  <a href="#install"><strong>Install</strong></a> ·
  <a href="docs/features.md"><strong>All features</strong></a> ·
  <a href="docs/README.md"><strong>Docs</strong></a>
</p>

<p align="center"><a href="docs/screenshots/workspace.png"><img src="docs/screenshots/workspace.png" alt="Hashbrown showing a release brief beside its workspace folders and files" width="960"></a></p>

## Features

Click a picture to see it full size.

<table>
  <tr>
    <td width="33%" valign="top"><a href="docs/screenshots/start-window.png"><img src="docs/screenshots/start-window.png" alt="Start window with recent files, folders, and saved workspaces" width="100%"></a><br><b>Start window</b></td>
    <td width="33%" valign="top"><a href="docs/screenshots/reading-light.png"><img src="docs/screenshots/reading-light.png" alt="Light page with a task list, a callout, a table, and a flowchart" width="100%"></a><br><b>Light theme</b></td>
    <td width="33%" valign="top"><a href="docs/screenshots/reading-dark.png"><img src="docs/screenshots/reading-dark.png" alt="The same Markdown page in a dark theme" width="100%"></a><br><b>Dark theme</b></td>
  </tr>
</table>

- **Workspaces for agent-written Markdown.** Browse and search a sidebar that follows file changes. The sidebar includes Markdown files that Git ignores, and a workspace can also include JSON or HTML. Create, switch, save, rename, or delete workspaces from the menu at the top of the sidebar or the start window. Pin files (including files outside the workspace’s folders) with right-click → Pin or File → Pin This File. Create files from the sidebar (`+` or a folder’s menu), blank or from your own Markdown templates under New from Template, opening in a new tab when the current tab already holds a page. Reopen a closed file tab with File → Reopen Closed Tab (`⇧⌘T`).
- **Tabs.** Switch tabs with ⌥⌘← and ⌥⌘→, or press ⌘1 through ⌘9 to jump to a tab by position. Right-click a tab in the top bar or sidebar and choose Rename Tab… to rename its file. For an untitled tab, choose where to save it.
- **Edit on the page.** Use Markdown shortcuts, a format bar, or `/` to insert blocks. Type `@` at the start of a word to link a heading on this page, a Markdown file in the window’s folders, or a Markdown file beside this one—or create a new file beside this page and link to it when no file has that name. Saving preserves the Markdown you did not change.
- **Spelling while you edit.** Misspelled words on the page, in tables, and in callouts are underlined. Suggestions are on the right-click menu. Nothing is autocorrected. Edit → Spelling and Grammar holds the panel (`⌘:`), the next misspelling (`⌘;`), and the switch. Checking starts on.
- **Word count.** View → Document Statistics (`⌥⌘I`) counts words, characters, and reading time for the page and the selection. View → Show Word Count keeps a count in the bottom corner of the page. The count starts off.
- **Command palette (`⇧⌘P`).** Commands, headings (`⌃⌘O`), recent files, and Markdown files in the window’s folders. Change Theme tries each theme on the front page as you move through the list.
- **Themes.** Settings → Appearance has 55 themes, with light and dark looks (83 in all). Match System follows the Mac. View → Theme lists the ones you used last. Print and PDF use Solar Dusk, the default light theme.
- **Review changes.** See Git changes in the margin and compare the page with a committed version. Files saved by another app reload when the window has no unsaved edits.
- **Print, export, and automate.** Print or export a PDF. Use the `hashbrown` command to open files, check links, list headings, list your saved workspaces (`hashbrown workspaces --json`), or export PDFs.

[See every feature](docs/features.md).

## Install

[Download the latest DMG from GitHub Releases](https://github.com/tommyent/hashbrown/releases/latest/download/Hashbrown.dmg). Open the disk image, drag Hashbrown to Applications, and open it from there.

macOS 14.0 or later, Apple silicon

The app still includes its Quick Look extension, which is no longer maintained. On macOS 27.3, Finder showed Apple’s Markdown preview even with Hashbrown’s extension selected. Open the file in Hashbrown to see images stored beside it. On macOS 26.5.1, Finder used Hashbrown’s preview.

Hashbrown is free, including editing.

## Docs

[Features](docs/features.md) · [Command line](docs/command-line.md) · [Privacy](docs/privacy.md)

## Credits

Hashbrown uses themes from Plannotator, syntax colors from Shiki, and Sparkle for software updates. See [Acknowledgements](ACKNOWLEDGEMENTS.md) for credits and license notices.
