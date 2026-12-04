#!/bin/zsh
# Puts Sparkle, the updater, in .build/Sparkle-<version> and prints that folder: Sparkle.framework for the app
# (scripts/build.sh, check.sh, render.sh) and bin/ for release.sh's key and appcast tools. Downloaded once, and
# only kept when it matches the checksum GitHub lists for the release.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=2.10.1
SHA256=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
DIR=".build/Sparkle-$VERSION"
if [[ ! -d "$DIR/Sparkle.framework" ]]; then
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
    curl -fsSL -o "$TMP/Sparkle.tar.xz" "https://github.com/sparkle-project/Sparkle/releases/download/$VERSION/Sparkle-$VERSION.tar.xz"
    [[ "$(shasum -a 256 "$TMP/Sparkle.tar.xz" | cut -d' ' -f1)" == "$SHA256" ]] \
        || { print -u2 -- "sparkle: Sparkle-$VERSION.tar.xz doesn't match its checksum"; exit 1 }
    mkdir "$TMP/Sparkle"
    tar -xJf "$TMP/Sparkle.tar.xz" -C "$TMP/Sparkle"
    mkdir -p .build
    mv "$TMP/Sparkle" "$DIR"
fi
print -r -- "$PWD/$DIR"
