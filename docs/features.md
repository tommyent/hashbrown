# Features

## Organize Markdown files in workspaces

Add folders to a window's sidebar with **File → Add Folder to Sidebar…** (`⇧⌘O`). Hashbrown lists Markdown files and the subfolders that contain them, including supported hidden tool folders. The sidebar includes Markdown files that Git ignores and updates as files change. Right-click a folder and choose **Hide Folder** to leave it out of the workspace. Each window keeps its own folders.

**File → Include JSON Files** and **File → Include HTML Files** add those file types to the sidebar. Both options start off and are saved with the workspace. JSON files open read-only, re-indented for reading. HTML files open read-only, so their source stays as written.

Click a file in the sidebar to switch to its tab. If the file isn’t open, Hashbrown opens it beside the current tab or uses the current tab if it’s a blank Untitled page. `⌘`-click keeps even a blank tab open. The same rules apply to pinned files and search results.

Press `⌥⌘F` to search folder and file paths. Words match in the order you type them. Press Return to open the first match, use Down and Return for another, or press Escape to clear the search. Press `⇧⌘F` to search inside files.

Use `⌥⌘←` and `⌥⌘→` to switch tabs or `⌘1` through `⌘9` to jump by position. Right-click a tab and choose **Rename Tab…** to rename its file.

Use **File → Save Workspace…** to name a window's folders. **File → Open Workspace** and the Dock menu open a saved workspace in a new window. Windows showing a workspace keep its folder list up to date. The start window offers **New Document**, **Open File…**, and **Open Folder…**. It also lists recent files, folders, and saved workspaces.

## Wiki links and backlinks

Use `@` when you want to pick a note from a list. Choosing **Harbor log.md** beside the current note writes a regular Markdown link, `[Harbor log](Harbor%20log.md)`. This is a good choice for files you share with other Markdown readers.

Use `[[Harbor log]]` to link by filename. If you move the note into an Archive folder within the workspace, the wiki link still works as long as the name is unique. The regular Markdown link needs the new path.

To show “the plan” and open the Low water heading, type `[[Pilot notes#Low water|the plan]]`. Use `[[#Reports]]` for a heading on this page.

Hashbrown looks beside the open note and in the window’s folders. A file in the same folder takes priority. If several notes still match, include the folder, as in `[[East/North bank]]`. **Check Links** reports missing notes, headings and ambiguous names. Following a link never creates a file.

To see which notes link to Harbor log, open it and choose **View → Show Backlinks** or search for `backlinks` in the command palette. Hashbrown reads saved Markdown notes on demand. Each note appears once, whether it uses a wiki link or a regular Markdown link. Code examples and hidden folders stay out. Choose a result to open the note.

PDF and HTML exports show the words of links to other wiki notes. The HTML export also links to headings within the page.

## Review a folder

Open a note and choose **File → Review This Folder**, or search for **Review This Folder** in the command palette. To start from another folder, right-click it in the sidebar and choose **Review This Folder**. The queue includes Markdown files in subfolders, in sidebar order. Folders hidden in the workspace stay out.

If the sidebar has no folders or pins, it shows the files in this review until you close the strip. You can click a file in the list to jump to it. Your saved workspace stays unchanged.

Use the arrows above the page or press `⌥⌘[` and `⌥⌘]` to move between files. Opening a file leaves the count unchanged. Choose **Mark Reviewed** (`⌃⌘Return`) to count the saved version. Choose **Reviewed** again to remove the mark.

Close the strip with **×**. Hashbrown remembers progress for that folder on this Mac. A file with a new modification date needs review again. Folder review leaves the comparison version in Local History alone.

## Read files as pages

Hashbrown reads Markdown, Quarto `.qmd`, plain text, JSON, HTML, YAML, CSV, and source files in a native view. Markdown pages show headings, lists, task boxes, callouts, code, local and web images, LaTeX, and Mermaid diagrams. Wide tables scroll sideways. JSON is pretty-printed for reading and opens read-only so its key order is not rewritten. Files that are not UTF-8 also open read-only to protect their bytes. Files over about 4 MB skip syntax colors.

![A rendered page with a task list, a callout, a table, and a flowchart](screenshots/reading-light.png)

Put a diagram in a fenced `mermaid` block. Hashbrown draws flowcharts, pie charts and common forms of four other diagrams.

- **State diagrams** use `stateDiagram-v2` or `stateDiagram`. Use `[*]` for the start and end, and a line like `Draft --> Ready : publish` for a transition.
- **Class diagrams** use `classDiagram`. List a class’s fields and methods inside braces, then link classes with relationships such as `Report *-- Reading`.
- **Gantt charts** use `gantt`. Give the first task a date like `2026-06-01`. Use whole days or weeks, sections, milestones and dependencies such as `after draft`.
- **Sequence diagrams** use `sequenceDiagram`. Add notes, activations, `autonumber`, loops and branches with `alt`, `opt` or `par`.

For nested states, schedules with excluded dates and other unsupported forms, Hashbrown shows the source so you can still read and edit it.

Pinch to zoom around the pointer, or use `⌘+`, `⌘−`, and `⌘0`. Find with `⌘F`, then move between matches with `⌘G` and `⇧⌘G`. `⌘R` puts the Markdown source beside the page.

Press `⌥⌘I` or choose **View → Document Statistics** for the page's word count, character count (with and without spaces), and estimated reading time, plus the same counts for the current selection. **View → Show Word Count** keeps a floating word count pill in the bottom corner of the page that updates as you read, write, or select text; click it for the full breakdown. The pill starts off. Both commands are also in the command palette (`⇧⌘P`). LaTeX formulas and YAML front matter count as their source text. Selections in HTML Preview are not counted; switch to Source to count a selection there. Hashbrown counts words on large pages in the background.

**Settings → Appearance** has 55 themes. Counting a theme's light and dark looks apart, there are 83. **Match System** follows the Mac and uses the themes you chose for light and dark mode. **View → Theme** lists the ones you used last. Web images load by default. Turn them off in **Settings → General**. See [Privacy](privacy.md) for network behavior.

**View → Command Palette…** (`⇧⌘P`) lists commands. Press → or Return to open a step. Press ← at the start of the field or Escape to go back one step. If there’s text to the left or a selection, ← works as it does in any text field.

Jump to headings (`⌃⌘O` opens them directly) or open recent files. **Open File** and **Search in Folder** use the sidebar's file types and hidden folders. Type `json`, `html` or `hidden` to find those settings. **Change Theme** tries each theme on the front page as you move through the list.

**New File**, **New Folder** and **New from Template** show the destination folder. The palette uses the open file’s folder when it belongs to the workspace and is visible, otherwise the first folder you added. **Switch Workspace** keeps the current tabs. **Open Workspace** opens a separate window. Search for `rename workspace`, `close other tabs` or `move tab` to manage the window.

Select a passage to **Copy as Markdown**. **Copy Location** includes the file and line, while **Copy Path** copies the file path. You can also pin a file, reveal it in Finder or **Export as Markdown Without Comments**. Type `source` to see Markdown beside the page, `history` for saved versions, `compare` for a comparison or `margin` for change marks.

Type `font` and choose **Change Page Font**, **Change Code Font**, **Change Sidebar and Tabs Font** or **Change Heading Font**. For a heading, choose its level first. Type part of a font name to narrow the list. Return applies the choice across windows. Escape goes back without applying it. **Default** resets just that font.

Pause on a family to preview it in the current window. **Change Font for This File** gives a saved Markdown page its own text font. **Use Global Font** returns it to the app setting. Code and headings with their own fonts keep them.

Search for **Text Size**, **Line Spacing**, **Reading Width**, **Editing Width** or **Editor Line Numbers** to adjust the layout. **Change Appearance** switches between Light, Dark and Match System. Type `settings` to open a specific Settings tab.

![The same rendered page in dark mode](screenshots/reading-dark.png)

**Edit → Copy** (`⌘C`) gives other apps your headings, lists, tables and links without the theme’s colors or fonts.

Press `⌘P` to print or `⇧⌘E` to export a PDF. Both use Solar Dusk, the default theme for light mode. Pages break between lines and table rows.

For a Markdown page, choose **File → Export as HTML…** or search for **Export as HTML** in the command palette. The result is one file with selectable text, heading links, tables, formulas and diagrams. It uses a light or dark reading style that follows the browser. The export leaves out review comments and scripts.

Hashbrown includes supported pictures from the note’s folder and its subfolders. Web pictures become links. A picture that can’t be included appears as its description. Relative links to other notes still need those files at the same relative paths.

## Make your own theme

In **Settings → Appearance → Custom Themes**, choose **Open Theme Guide** to open an [editable copy](themes.md) in Hashbrown. Edit the example and choose **Apply Theme from Page** in the command palette. Keep one JSON code block on the page. Applying it updates the theme for the current appearance. Saving the page keeps the Markdown draft.

A theme is a short JSON file of colors. Choose **View → Theme → Custom Themes → Import Theme…**, or **Custom Themes** in **Settings → Appearance**, to add one. Pick an imported theme from **Custom Themes** or with **Change Theme** in the command palette. To update a theme, import the edited file again. **Remove Theme** in the same menu takes it out and leaves the file alone.

The [theme guide](https://tommyent.github.io/hashbrown/themes.html) lists every color key and has a prompt to give a coding agent. Start from [Harbor.json](Harbor.json), or save the same example with **Custom Themes → Save Example Theme…**.

## Typography

In **Settings → Typography**, choose fonts for the sidebar and tabs, page text, and code. Set text size and line spacing under **Fonts**. If the chosen font lacks a bold or italic face, Hashbrown uses a system font for the emphasized words. Under **Headings**, choose a font and theme color for each level.

**Layout** sets separate reading and editing widths, page alignment, section indentation, and absolute or relative file line numbers in Edit. Wrapped lines keep one number. A table or other block displayed as a single item shows the first line of its source. Hidden blank lines and code fences still count.

To show a note cover, put a line such as `cover: images/banner.jpg` in the YAML front matter. Use an image in the note’s folder or a subfolder. Under **Layout**, choose **Scroll with page** or **Pinned**. The default, **Hidden**, keeps the image path in your file.

## Edit on the page

Turn on **Edit Page** (`⌘E`) to type directly into a Markdown page, tick task boxes, or use the format bar and **Format** menu. They offer bold, italic, strike, code, links, headings, lists, quotes, and code blocks. A new page is ready to edit and saves as Markdown. Saving rewrites changed blocks while keeping untouched Markdown, spacing, and line endings. Undo remains available after leaving Edit, zooming, or changing themes; the source pane has its own undo. While editing, misspelled words on the page, in table cells, and in callouts are underlined with spelling suggestions on right-click and are never autocorrected. Checking starts on. Code, math, link targets, and inline HTML tags stay unmarked, and reading mode shows no spell-check marks. Use **Edit → Spelling and Grammar** (`⌘:` for the Spelling and Grammar panel, `⌘;` to jump to the next misspelling, or **Check Spelling While Typing**) to review and accept fixes.

Choose **Edit → Review Spelling** or search for **Review Spelling** in the command palette. The list beside the page checks Markdown prose and plain text. Select a word to jump to it. Click a suggestion to apply it, or **Dismiss** to skip that occurrence for this review. Use **Undo** to reverse a correction. For a table cell or callout, right-click the underlined word in its editor.

On the page, type `**bold**` to make **bold** text as you type the last asterisk. Type `\**bold**` to keep the asterisks. Code spans and code blocks keep asterisks as typed.

Markdown markers become page structure as you type: `#` and a space start a heading, `-` starts a list, `1.` a numbered list, `[]` a task, and `>` a quote. A code fence or `---` followed by Return makes a code block or divider. Tab and Shift-Tab indent and outdent list items; Backspace at the start of one makes a paragraph.

The **Insert** menu and the plus button add pictures, tables, code blocks, diagrams, formulas, dividers, and callouts. Type `/` on an empty line to see the list. Scroll and click a row, or type to narrow the list, choose with the arrow keys, and press Return.

Choose **Insert → Table of Contents** or type `/toc` on an empty line to insert a list of Markdown links. Subheadings nest under their sections. If the page starts with a single top-level title above other headings, the list starts with the first section. You can edit the list like any other text. It stays as written when you rename a heading.

In the `/` menu and command palette, hover over a command to select it. You can move the pointer away and press Return to run it.

Press Escape in a code block or callout to continue below it. Return does the same at the end of a code block or while editing a callout. Use Shift-Return for another line inside either block. To insert a command between two callouts, click the gap and type `/`.

- `/h1` through `/h6` start headings. `/today` inserts the local date as YYYY-MM-DD. `/date` opens a calendar.
- `/link` opens the link dialog. Use `/file` or **Link to File…** in the `@` list to choose a file anywhere on your Mac.
- `/page` creates a Markdown file and inserts a link to it. Undo removes the link and leaves the file in place.
- `/bookmark` makes an HTML link card. Enter a full address including `https://` or `http://`.

Drop or paste a picture to place it on the page. Hashbrown copies it into `images/` beside the page unless it is already in the page's folder, its repository, or a sidebar folder. A dropped file becomes a link. A pasted web address becomes a link named for the page's title, or links the selected text. Pasted Markdown with structure arrives as blocks.

For a Markdown picture in a paragraph of its own, with a blank line above and below it, drag its bottom-right corner to resize it proportionally. Right-click and choose **Image Size** for preset widths or **Automatic Size**. Hashbrown remembers the display width on this Mac and leaves the original image and Markdown unchanged.

Use `⌘K` to link a web address, a heading on the page, or another Markdown file in the window's folders. Type `@` at the start of a word to link a heading on this page, a Markdown file in the window's folders, or a Markdown file beside this one. Links to Markdown files open in Hashbrown at the named section; `⌘`-click opens a new tab. In a table, Tab moves to the next cell and adds a row after the last cell. The table menu and context menu add or delete rows and columns and align columns. Click a callout's text or a formula to edit it; a callout's context menu changes its kind. Click a diagram, or choose **Format → Edit Diagram**, to edit its Mermaid source; `⌘↩` redraws it. Click an HTML block, or choose **Format → Edit HTML**, to edit its source; `⌘↩` applies it.

Hold ⌘ over a file path on the page. A pointing hand means the file exists. Command-click to open a Markdown file in a new tab or switch to its tab if it’s already open. Hashbrown reveals scripts, executables and Terminal profiles in Finder, whether you click a path or a link to one. Other files open in their default apps.

Hashbrown looks for `notes/review.md` relative to the open note first, then from the root of its Git repository. Use `./` or `../` to look only from the note’s folder. Absolute paths and paths starting with `~/` work too. Put backticks around a path that contains spaces, like `` `June review.md` ``.

Command-click `notes.md:120` or `notes.md#L120` to jump to line 120. An exact filename takes priority. Other apps receive the file without the line number.

VoiceOver reads task boxes as checkboxes and table and callout links as links, and can activate them. **Format → Toggle Task** (`⌥⌘↩`) also works from the keyboard.

## Comment on words in Markdown

Select words inside a paragraph, heading, or list item and choose **Format → Comment…** (`⇧⌘M`), **Comment…** from the context menu, or **Comment…** in the command palette (`⇧⌘P`). This works in both reading mode and Edit. Type your note in the popover and press Return to post (`⇧↩` adds a line break; Escape cancels). Commenting is disabled inside tables, callouts, code blocks, raw HTML blocks, and selections that cross blocks or list items.

Commented words get a soft wash of the theme's colour and a small comment icon in the margin beside their first line. Pointing at the icon strengthens the wash on its words. Click the icon (or, while reading, the washed words) to open the thread popover, read entries, post a reply, or click **Resolve** to remove the comment. Adding, replying, and resolving are each one undo step and mark the window edited.

Hashbrown stores comments inside the Markdown file itself as hidden HTML comments—`<!--c:ID-->…<!--/c:ID-->` around the words and a trailing `<!-- hashbrown:comments … -->` block at the end of the file—so other Markdown viewers and GitHub draw the bare sentence. Hashbrown hides the markers and block on the page, in word counts, in Find, in spelling, and in heading anchors, and leaves untouched blocks byte-for-byte intact.

**Copy**, **Copy as Markdown**, **Copy Section as Markdown**, PDF export, printing, and Quick Look leave comments out. **File → Export as Markdown Without Comments…** saves a copy of the file without markers or the comments block. Coding agents and scripts can list, answer, and resolve comments from the command line with `hashbrown comments`.

## Files from agents

When a coding agent runs `hashbrown open report.md`, the file opens as a tab in one **From agents** window. The sidebar groups files by the agent that sent them, with a dot beside each one you haven’t read. **Mark Read** (`⌃⌘Return`) closes the tab and keeps the file in the list. If the file changes later, its dot comes back. Files you haven’t read open again the next time Hashbrown starts. **Window → From Agents** opens the window again.

A file in a temporary folder is copied to **From agents** in your default folder, so you can still read it after the original is gone. The default folder is `Documents/Hashbrown`, and the Save panel for a new page starts there too. Change it in **Settings → General**.

## Chat with an agent

![A field guide review from an agent, with a chat about it beside the page](screenshots/chat.png)

If you use the Rex terminal, you can write to an agent about the page you’re reading. Choose **View → Chat with Agent**, or click the speech bubbles at the right of the top bar, and pick an agent running in Rex on this Mac. Those working in the file’s folder are listed first.

Type a message and press Return. `⇧Return` starts a new line. Hashbrown saves the page, then types your message and the file’s path into the agent’s pane. It mentions new comments too, so you can comment on the page and press **Send** with the message empty. If there are no comments, **Send** asks the agent to read the page. Nothing is sent when nothing is new to the agent.

The agent’s answers appear beside the page. While the chat is closed, its button shows how many are new. Your message tells the agent how to answer, with `hashbrown chat`. Some agents ask for your permission in their pane before they run it.

Hashbrown types nothing while the agent is waiting for your answer in its pane, or while unsent text is waiting there. It tells you why, and you can copy the message instead.

The chat is kept on this Mac, outside the document. For an HTML file, choose **Source** first.

## Review files and links

In a Git folder, green bars in the margin mark new blocks, amber bars mark changed blocks, and a red notch marks removed blocks. The toolbar counts changes. **View → Version History** lists committed versions. **View → Compare with Selected Version** (`⌃⌘D`) shows line changes beside the page. The sidebar also marks changed and new files.

For a Markdown file without a committed version, choose **View → Local History** or click **±**. Select a timestamp to see changes against that version. **Compare** shows the lines side by side. **Restore…** replaces the current page with the selected version in one undoable edit.

The margin shows changes since you first opened the file or last chose **Mark Changes as Reviewed**. Saving adds a version and keeps that review point. Changes by other apps are recorded when Hashbrown sees them. At the limit of 30 versions or 16 MB per file, Hashbrown makes space by thinning out older bursts of saves first. The history panel’s **…** menu lets you clear or disable [local history](privacy.md) for this file.

**Check Links…** (`⌃⌘L`) checks this page and follows links to saved Markdown files, even across folders. Each file is checked once. Click a problem to open its note with the broken link or picture marked. As you write, red underlines mark broken links on the current page. **Check Web Links** contacts the servers for web addresses found across the checked files. Find also searches diagram labels.

Hashbrown reloads a file when another app or coding agent saves it, including in a background tab, unless the window has unsaved edits. **Open With** remembers the last app. The Dock menu lists recent files and can clear them.

## Preview in Finder

Hashbrown still bundles its Quick Look extension for Markdown, Quarto, JSON, YAML, CSV, and plain text. The extension is no longer maintained. **Settings → Quick Look** has per-type switches and a **Repair Quick Look** button.

On macOS 26.5.1, Finder used Hashbrown’s preview. On macOS 27.3, Finder showed Apple’s Markdown preview even with Hashbrown’s extension selected. Open the file in Hashbrown to see images stored beside it.
