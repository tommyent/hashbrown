# Command line

The command is bundled at `Hashbrown.app/Contents/Helpers/hashbrown`. **Settings → Command Line** can link it into `/usr/local/bin`. macOS asks for an administrator’s password when that folder needs one.

```sh
hashbrown open notes.md --heading "Set up"   # Open a file at a heading
hashbrown open notes.md:120                  # Open a file at a line
hashbrown check docs README.md               # Check local links and images
hashbrown check docs --web --json            # Check web links and return JSON
hashbrown outline README.md --json           # List headings, lines, and anchors
hashbrown comments notes.md --json           # List comments, words, lines, and replies
hashbrown comments notes.md --reply 7f3a1b "Yes, cold cache." --by claude
hashbrown comments notes.md --resolve 7f3a1b # Remove a comment and its markers
hashbrown chat notes.md                      # Read the chat about a file
hashbrown chat notes.md --reply "Done."      # Answer in the chat
hashbrown pdf README.md -o README.pdf        # Export a PDF
hashbrown html notes.md -o notes.html        # Create a standalone HTML page
hashbrown workspaces --json                  # List saved workspaces and their folders
hashbrown theme guide                        # Read the offline theme guide
hashbrown theme example                      # Print Harbor.json
hashbrown theme check Fjord.json --json      # Check a theme without importing it
```

`hashbrown html notes.md` creates `notes.html` beside the Markdown file. To choose another location, use `-o` with a new `.html` or `.htm` filename. The command leaves existing files untouched. It embeds supported local pictures, keeps web pictures as links and omits review comments.

For a coding agent, start with `hashbrown theme guide`. The [guide](themes.md) and [example](Harbor.json) ship with the app. `theme check` uses the importer’s file size, color and contrast rules. It returns 0 for a valid theme, 1 for an unreadable or invalid file and 2 for incorrect usage. With `--json` the result contains `valid` and either `name` or `error`. Only the app checks for a name already in use and asks before replacing a theme with the same id.

Given a folder, `check` scans Markdown files, including those Git ignores. It uses the sidebar’s default folder scan and ignores window-specific settings such as hidden folders. Name a file explicitly to check it regardless of the folder scan rules. Exit codes are 0 if the check finds no issues, 1 if it finds a broken link, and 2 for misuse. Its JSON contains `files`, `links`, `web`, and `issues`. Each issue includes the file, link text, target, problem, image flag, and a line number when found. `--web` also asks each web address's server.

`comments` reads and updates hidden comments in a Markdown file without modifying untouched parts of the file. Listing (`hashbrown comments <file> [--json]`) reports each comment's `id`, `words`, `line`, `entries` (`author`, `date`, `text`), and `status` (`open`, `markers-without-lines`, or `lines-without-markers`). `--reply <ID> <text> [--by <name>]` appends an answer (defaulting `--by` to the current account name), and `--resolve <ID>` removes the comment's markers and lines, deleting the trailing comments block when no non-blank lines remain. Exit codes are 0 on success, 1 when a named comment ID is not found, and 2 for misuse.

`chat` is how a coding agent answers a message sent from [Hashbrown’s chat](features.md#chat-with-an-agent). `--reply <text>` adds an answer, which appears beside the page. `--reply -` reads the answer from standard input. The answer is signed with the agent’s name, or the one given with `--by`. Without `--reply`, the command prints the chat. With `--json`, each message has an `author`, `date` and `text`. Exit codes are 0 on success, 1 when a reply names a file with no chat, and 2 for misuse.

A file that an agent opens with `hashbrown open` goes to the [From agents window](features.md#files-from-agents), under the agent’s name. Use `--from <name>` and `--model <name>` to say who sent it. `--link` prints the `hashbrown://` link and opens nothing.

`workspaces` reads the workspaces saved in Hashbrown (File → Save Workspace) and changes nothing. Its JSON is a list with each workspace's `name`, its `folders`, the `hidden` folders inside them, and `includeJSON` and `includeHTML`, which say whether its sidebar also lists JSON or HTML files.

For a line number, you can also use `--line 120` or run `hashbrown open 'notes.md#L120'`. Hashbrown also accepts `hashbrown://open?path=/full/path.md&heading=Set%20up` or `hashbrown://open?path=/full/path.md&line=120`.
