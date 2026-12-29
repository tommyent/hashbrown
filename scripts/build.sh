#!/bin/zsh
# Builds dist/Hashbrown.app. For a release, scripts/release.sh sets OPT=-O and SIGN to a Developer ID.
set -euo pipefail
cd "$(dirname "$0")/.."
OPT="${OPT:--Onone}"
SIGN="${SIGN:--}"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
SPARKLE="$(scripts/sparkle.sh)"
TARGET="arm64-apple-macosx14.0"
APP="dist/Hashbrown.app"
APPEX="$APP/Contents/PlugIns/HashbrownQuickLook.appex"
# The commit the app is built from, kept in its Info.plist for `hashbrown --version`: "-dirty" when a file that goes
# into the app isn't as committed, "unknown" outside Git.
COMMIT="$(git rev-parse HEAD 2>/dev/null)" || COMMIT=unknown
[[ -z "$(git status --porcelain -- Sources Support Resources Examples docs/Harbor.json docs/themes.md docs/releases scripts/build.sh scripts/sparkle.sh LICENSE ACKNOWLEDGEMENTS.md 2>/dev/null)" ]] || COMMIT+=-dirty
rm -rf dist
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APPEX/Contents/MacOS"

echo "Compiling Hashbrown…"
swiftc -parse-as-library -module-name Hashbrown -target "$TARGET" -sdk "$SDK" "$OPT" -swift-version 5 \
  -framework AppKit -framework SwiftUI -framework PDFKit -framework UniformTypeIdentifiers -framework WebKit \
  -F "$SPARKLE" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  Sources/HashbrownCore/*.swift Sources/HashbrownApp/*.swift \
  -o "$APP/Contents/MacOS/Hashbrown"

echo "Compiling Quick Look…"
swiftc -parse-as-library -module-name HashbrownQuickLook -target "$TARGET" -sdk "$SDK" "$OPT" -swift-version 5 \
  -framework AppKit -framework PDFKit -framework QuickLook -framework QuickLookUI -framework UniformTypeIdentifiers \
  -application-extension -Xlinker -e -Xlinker _NSExtensionMain \
  Sources/HashbrownCore/*.swift Sources/HashbrownQuickLook/*.swift \
  -o "$APPEX/Contents/MacOS/HashbrownQuickLook"

echo "Compiling the command-line tool…"
mkdir -p "$APP/Contents/Helpers"
swiftc -module-name HashbrownCLI -target "$TARGET" -sdk "$SDK" "$OPT" -swift-version 5 \
  -framework AppKit -framework PDFKit -framework UniformTypeIdentifiers \
  Sources/HashbrownCore/*.swift Sources/HashbrownCLI/*.swift \
  -o "$APP/Contents/Helpers/hashbrown"

cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/QuickLookInfo.plist "$APPEX/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :HashbrownGitCommit string $COMMIT" "$APP/Contents/Info.plist"
cp Resources/AppIcon.png "$APP/Contents/Resources/AppIcon.png"
cp docs/Harbor.json docs/themes.md "$APP/Contents/Resources/"
# Hashbrown › What's New: every version's release notes, the newest first.
cat docs/releases/*.md(nOn) > "$APP/Contents/Resources/WhatsNew.md"
cp Examples/welcome.md "$APP/Contents/Resources/welcome.md" 2>/dev/null || true
# Hashbrown's own licence, beside the notices of what it's built with (the themes, Sparkle) that
# Hashbrown › Acknowledgements shows.
cp LICENSE "$APP/Contents/Resources/LICENSE"
cp ACKNOWLEDGEMENTS.md "$APP/Contents/Resources/ACKNOWLEDGEMENTS.md"
# The agents' marks on the tabs of files they sent (LobeHub Icons, MIT: the licence goes with them).
mkdir -p "$APP/Contents/Resources/AgentIcons"
cp Resources/AgentIcons/claudecode.svg Resources/AgentIcons/gemini.svg Resources/AgentIcons/grok.svg Resources/AgentIcons/openai.svg \
  Resources/AgentIcons/LICENSE "$APP/Contents/Resources/AgentIcons/"
# Sparkle with its symlinks; its XPC services are for sandboxed apps, which Hashbrown isn't, so they stay out.
mkdir -p "$APP/Contents/Frameworks"
rsync -a --exclude XPCServices "$SPARKLE/Sparkle.framework" "$APP/Contents/Frameworks/"

ICONSET="dist/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z $size $size Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z $double $double Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

# A real identity gets the hardened runtime and a secure timestamp, which notarization requires. Nested code is
# signed first, deepest first and without --deep, as Sparkle's documentation signs its framework.
HARDEN=()
if [[ "$SIGN" != "-" ]]; then HARDEN=(--options runtime --timestamp); fi
FW="$APP/Contents/Frameworks/Sparkle.framework"
for code in "$FW/Versions/B/Autoupdate" "$FW/Versions/B/Updater.app" "$FW"; do
  codesign --force --sign "$SIGN" "${HARDEN[@]}" "$code"
done
codesign --force --sign "$SIGN" "${HARDEN[@]}" --entitlements Support/QuickLook.entitlements "$APPEX"
codesign --force --sign "$SIGN" "${HARDEN[@]}" "$APP/Contents/Helpers/hashbrown"
codesign --force --sign "$SIGN" "${HARDEN[@]}" "$APP"
echo "Built $APP"
