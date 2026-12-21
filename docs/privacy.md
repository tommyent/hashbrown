# Privacy and network access

Hashbrown opens the files and folders you choose on your Mac. Local link checks read those files without contacting the websites in them. The command-line `hashbrown check` behaves the same way unless you add `--web`.

## Local history and display settings

For saved UTF-8 Markdown files without a committed Git version, Hashbrown automatically keeps copies of the text it sees on this Mac. This includes edits made by other apps. Each file has room for up to 30 versions and 16 MB, including the version you last reviewed. A version that cannot fit alongside the review point is skipped.

Hashbrown stores these copies in Application Support under a hash of the file path. The text is readable by your Mac account. When Hashbrown follows a rename to a path with no history, it moves the history too. Deleting a file or moving it while it’s closed can leave history at the old path. Before removing a sensitive file, open **Local History → … → Disable Local History** to erase its stored versions and stop recording. **Clear Local History** starts again with the saved text.

File-specific fonts and image widths are separate display settings. Clearing history keeps them.

Folder review keeps the paths and modification dates of files you mark reviewed in Hashbrown’s settings on this Mac. Removing a review mark removes that file’s entry for the folder. The review record contains no page text.

## Chats and files from agents

Hashbrown keeps a chat with an agent as readable text in `~/Library/Application Support/com.tommyent.hashbrown/Chats`, with a file for each document. The document itself holds none of it. Delete that folder to erase the chats. A message you send is typed into the agent’s pane in Rex on this Mac. What happens to it, and to the file it names, then depends on the agent and its service.

Files that agents open from temporary folders are copied into your default folder. **Remove from List** leaves the copy there until you delete it.

## Web images

Images with web addresses load from their servers by default. Those servers can learn that you opened a document containing their images. Turn off **Load images from the web** in Settings to leave them as links instead.

## HTML export

Before sharing an HTML export, check the local pictures referenced by the note. The exported file includes copies of supported pictures in the note’s folder and subfolders, which can include image metadata. Web pictures become links. Hashbrown leaves out review comments.

## Checking web links

**Check Web Links** in the app and `hashbrown check --web` in the command line contact each linked website to see whether its page responds. Use the local link check when you do not want those requests.

## Updates

Hashbrown uses Sparkle for software updates. A check contacts the [update feed on GitHub Pages](https://tommyent.github.io/hashbrown/appcast.xml). When you download an update, Sparkle fetches the signed disk image from GitHub Releases. These requests do not include your documents or workspace contents.
