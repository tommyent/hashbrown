# Command line

The command is bundled at `Hashbrown.app/Contents/Helpers/hashbrown`. **Settings → Command Line** can link it into `/usr/local/bin`.

```sh
hashbrown open notes.md --heading "Set up"   # Open a file at a heading
hashbrown open notes.md:120                  # Open a file at a line
hashbrown check docs README.md               # Check local links and images
hashbrown check docs --web --json            # Check web links and return JSON
hashbrown outline README.md --json           # List headings, lines, and anchors
hashbrown pdf README.md -o README.pdf        # Export a PDF
hashbrown workspaces --json                  # List saved workspaces and their folders
```

Given a folder, `check` scans Markdown files, including those Git ignores. It uses the sidebar’s default folder scan and ignores window-specific settings such as hidden folders. Name a file explicitly to check it regardless of the folder scan rules. Exit codes are 0 if the check finds no issues, 1 if it finds a broken link, and 2 for misuse. Its JSON contains `files`, `links`, `web`, and `issues`. Each issue includes the file, link text, target, problem, image flag, and a line number when found. `--web` also asks each web address's server.

`workspaces` reads the workspaces saved in Hashbrown (File → Save Workspace) and changes nothing. Its JSON is a list with each workspace's `name`, its `folders`, the `hidden` folders inside them, and `includeJSON` and `includeHTML`, which say whether its sidebar also lists JSON or HTML files.

For a line number, you can also use `--line 120` or run `hashbrown open 'notes.md#L120'`. Hashbrown also accepts `hashbrown://open?path=/full/path.md&heading=Set%20up` or `hashbrown://open?path=/full/path.md&line=120`.
