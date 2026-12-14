#!/bin/zsh
# Core unit tests, then the app's edit-path checks (Tests/AppChecks), built with the app's own sources.
#   scripts/check.sh                       all of them
#   scripts/check.sh --only <check>...     these app checks alone, by name (checkUndo); a wrong name lists them all
#   scripts/check.sh --build-only <path>   the app checks' binary, written to <path> and not run, for its other modes
#                                          (--cold-spell, --window-checks) or another Mac: copy Sparkle.framework from
#                                          the folder scripts/sparkle.sh prints to beside it
# OPT=-O builds the app checks optimized, as checkPerformance needs.
set -euo pipefail
usage() { print -u2 -- "usage: scripts/check.sh [--only <check>... | --build-only <path>]"; exit 2 }
ONLY=()
BUILT=""
case "${1:-}" in
    "") ;;
    --only) (( $# >= 2 )) || usage; ONLY=("$@") ;;
    --build-only) (( $# == 2 )) && [[ -n "$2" ]] || usage; BUILT="${2:a}" ;;
    *) usage ;;
esac
cd "$(dirname "$0")/.."
if [[ -z "${1:-}" ]]; then swift test; fi
SDK="$(xcrun --sdk macosx --show-sdk-path)"
SPARKLE="$(scripts/sparkle.sh)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
echo "Compiling app checks…"
if ! swiftc -parse-as-library -module-name Hashbrown -target arm64-apple-macosx14.0 -sdk "$SDK" "${OPT:--Onone}" -swift-version 5 \
  -D APP_CHECKS \
  -framework AppKit -framework SwiftUI -framework PDFKit -framework UniformTypeIdentifiers -framework WebKit \
  -F "$SPARKLE" -framework Sparkle -Xlinker -rpath -Xlinker "$SPARKLE" -Xlinker -rpath -Xlinker @executable_path \
  Sources/HashbrownCore/*.swift Sources/HashbrownApp/*.swift Tests/AppChecks/*.swift \
  -o "${BUILT:-$OUT/app-checks}" > "$OUT/build.log" 2>&1; then
  grep -A3 "error:" "$OUT/build.log"
  exit 1
fi
if [[ -n "$BUILT" ]]; then print -r -- "$BUILT"; exit 0; fi
"$OUT/app-checks" "${ONLY[@]}"
