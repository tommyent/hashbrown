#!/bin/zsh
# Core unit tests, then the app's edit-path checks (Tests/AppChecks), built with the app's own sources.
set -euo pipefail
cd "$(dirname "$0")/.."
swift test
SDK="$(xcrun --sdk macosx --show-sdk-path)"
SPARKLE="$(scripts/sparkle.sh)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
echo "Compiling app checks…"
if ! swiftc -parse-as-library -module-name Hashbrown -target arm64-apple-macosx14.0 -sdk "$SDK" -Onone -swift-version 5 \
  -D APP_CHECKS \
  -framework AppKit -framework SwiftUI -framework PDFKit -framework UniformTypeIdentifiers -framework WebKit \
  -F "$SPARKLE" -framework Sparkle -Xlinker -rpath -Xlinker "$SPARKLE" \
  Sources/HashbrownCore/*.swift Sources/HashbrownApp/*.swift Tests/AppChecks/*.swift \
  -o "$OUT/app-checks" > "$OUT/build.log" 2>&1; then
  grep -A3 "error:" "$OUT/build.log"
  exit 1
fi
"$OUT/app-checks"
# In a process of its own: AppKit ties every live toolbar of the document's name into one family, so toolbars and
# sidebars the other checks leave behind would change what it tests, and its windows would change theirs.
"$OUT/app-checks" --toolbar-family
