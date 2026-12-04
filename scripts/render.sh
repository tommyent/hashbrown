#!/bin/zsh
# Draws a file as Hashbrown's page shows it and writes the picture, with no window on screen:
#   scripts/render.sh README.md page.png [width] [dark] [theme=id] [edit] [caret=words]
# `theme=synthwave-84` draws it in that theme (with `dark` for the dark look of one that has both);
# `edit` draws it as it is while editing, with the first HTML block's source open; `caret=words` puts the
# caret just after those words, which shows the HTML tags of the element there.
# For looking at a rendering from the command line or from a coding agent. It builds the app checks'
# binary (the page's own code) and runs its --render mode. Pictures are found beside the file, as in the app.
set -euo pipefail
cd "$(dirname "$0")/.."
(( $# >= 2 )) || { print -u2 -- "usage: scripts/render.sh <file> <out.png> [width] [dark] [theme=id] [edit] [caret=words]"; exit 2 }
SDK="$(xcrun --sdk macosx --show-sdk-path)"
SPARKLE="$(scripts/sparkle.sh)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
if ! swiftc -parse-as-library -module-name Hashbrown -target arm64-apple-macosx14.0 -sdk "$SDK" -Onone -swift-version 5 \
  -D APP_CHECKS \
  -framework AppKit -framework SwiftUI -framework PDFKit -framework UniformTypeIdentifiers \
  -F "$SPARKLE" -framework Sparkle -Xlinker -rpath -Xlinker "$SPARKLE" \
  Sources/HashbrownCore/*.swift Sources/HashbrownApp/*.swift Tests/AppChecks/*.swift \
  -o "$OUT/app-checks" > "$OUT/build.log" 2>&1; then
  grep -A3 "error:" "$OUT/build.log"
  exit 1
fi
"$OUT/app-checks" --render "${1:a}" "${2:a}" "${@:3}"
print "${2:a}"
