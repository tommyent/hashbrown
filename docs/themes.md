# Make a Hashbrown theme

Pick **Edit** (⌘E) and change the colors in the JSON block below. Give your theme a new `id` and `name` to keep Harbor too. Press ⇧⌘P and choose **Apply Theme from Page** to use the colors in the current appearance.

Hashbrown stores a copy. Saving this page saves your Markdown draft. To share the theme, copy just the JSON block into a plain text file with a `.json` extension.

```json
{
  "id": "harbor",
  "name": "Harbor",
  "light": {
    "paper": "#F4F8F3",
    "ink": "#17383F",
    "accent": "#00776D",
    "link": "#2666A2",
    "code": "#E3EEE9",
    "second": "#EC9144"
  },
  "dark": {
    "paper": "#0F2631",
    "ink": "#DDF1ED",
    "accent": "#6FE2C6",
    "link": "#92CDFF",
    "code": "#142F3B",
    "second": "#F6AF70"
  }
}
```

## Where the window colors come from

- **Sidebar and window** use `paper` with 5% black in a light look and 30% black in a dark look. The selected tab in the sidebar uses a tint of `accent`.
- **Tabs across the top** use `ink` for the selected title and a faint fill. Other titles use `muted`.
- **Top bar** blends `accent`, `second` and `focus` from left to right over `paper`. Turn off **Gradient in the top bar** in Appearance to use the window background.

There are no separate sidebar, tab or bar keys. For a different gradient, try changing `second` and adding `focus` to each look.

## File format

Use one JSON object up to 16 KB. Its only keys are `id`, `name`, `light` and `dark`. Include at least one look. A single look works in either appearance.

- `id` takes 1–64 ASCII letters, digits, underscores or hyphens. Case is ignored. Reuse an id to update an existing custom theme after confirmation.
- `name` takes 1–48 characters on one line. Pick a unique name, including among built-in themes.
- Each look needs `paper`, `ink` and `accent`. Use six hex digits with an optional leading `#`. Leave out any optional colors you want Hashbrown to choose.

| Color | Used for | Default |
| --- | --- | --- |
| `paper` | Page background | Required |
| `ink` | Text and code | Required |
| `accent` | Controls, caret, quotes and selection | Required |
| `muted` | Quiet text and diagram outlines | ink |
| `second` | Secondary color | accent |
| `link` | Links | accent |
| `line` | Rules and table grid | accent |
| `code` | Code and diagram backgrounds | paper |
| `node` | Diagram boxes | code |
| `header` | Table header background | code |
| `find` | Search matches | #FBE18B light, #F3B743 dark |
| `focus` | Find bar rim and end of the top bar | find |
| `accentInk` | Symbols on the accent | paper |
| `keyword`, `type` | Code keywords and types | accent |
| `string`, `number` | Code strings and numbers | second |
| `comment` | Code comments | muted |
| `note`, `tip`, `important`, `warning`, `caution` | Callouts | accent |

The backgrounds `paper`, `code`, `node` and `header` need 4.5:1 contrast against black in a light look and white in a dark look. The table header must also keep the text readable. Hashbrown adjusts low-contrast text toward black or white.

## Make one with an agent

Give an agent this page or the bundled `hashbrown` command. For example, ask it to make a coastal theme.

> Read the output of `hashbrown theme guide`. Start with `hashbrown theme example`. Create Fjord.json with the id fjord, the name Fjord and light and dark looks in cool grays and deep blue. Run `hashbrown theme check Fjord.json` and fix any errors. Leave the file for me to import.

The command is inside the app at `Hashbrown.app/Contents/Helpers/hashbrown`. It works offline. **Import Theme…** in **View → Theme → Custom Themes** opens a JSON file. **Remove Theme** leaves the original file alone.
