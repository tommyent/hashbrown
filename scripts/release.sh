#!/bin/zsh
# Official build: the checks, an optimized app signed with the Developer ID and the hardened runtime, then a
# notarized, stapled app inside a notarized, stapled dist/Hashbrown-<version>.dmg, the same bytes as
# dist/Hashbrown.dmg, its checksum, Sparkle's feed (dist/updates/appcast.xml) and dist/manifest.txt.
# Fails closed: it exits non-zero unless Apple accepts both submissions, both staples validate and Gatekeeper
# accepts the app and the disk image. Needs a "Developer ID Application" identity (DEVELOPER_ID picks one when
# there are several), a notarytool keychain profile (NOTARY_PROFILE, default "notary"), saved once with
#   xcrun notarytool store-credentials notary
# Sparkle's EdDSA key in the login Keychain (made once with generate_keys --account com.tommyent.hashbrown,
# its public half in Support/Info.plist as SUPublicEDKey) and the release notes in docs/releases/<version>.md.
#
#   scripts/release.sh            the release
#   scripts/release.sh --dry-run  everything that needs no answer from Apple: checks, build, signatures and
#                                 dist/Hashbrown-<version>-dry-run.dmg. Signed but not notarized: never ship it.
set -euo pipefail
cd "$(dirname "$0")/.."
fail() { print -u2 -- "release: $1"; exit 1 }

DRY=0
case "${1:-}" in
    "") ;;
    --dry-run) DRY=1 ;;
    *) print -u2 -- "usage: scripts/release.sh [--dry-run]"; exit 2 ;;
esac
PROFILE="${NOTARY_PROFILE:-notary}"
KEY_ACCOUNT=com.tommyent.hashbrown   # Sparkle's EdDSA key in the login Keychain, kept apart from other apps' keys
path+=("$(scripts/sparkle.sh)/bin")   # generate_keys and generate_appcast, after anything earlier on the PATH
NOTES="docs/releases/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Support/Info.plist).md"

if [[ -z "${DEVELOPER_ID:-}" ]]; then
    IDS=("${(@f)$(security find-identity -v -p codesigning | sed -n 's/.*"\(Developer ID Application: [^"]*\)"$/\1/p' | sort -u)}")
    (( ${#IDS} == 1 )) && [[ -n "${IDS[1]}" ]] || fail "set DEVELOPER_ID: expected one Developer ID Application identity in the Keychain"
    DEVELOPER_ID="${IDS[1]}"
fi
TEAM="${${DEVELOPER_ID##*\(}%\)}"

if (( ! DRY )); then
    git diff --quiet HEAD -- || fail "commit the tracked changes first: a release is built from a commit"
    [[ -z "$(git status --porcelain -- Sources Support Resources Examples scripts Package.swift LICENSE docs/releases)" ]] \
        || fail "commit or remove the untracked build files first: a release is built from a commit"
    # Before the build, so a profile that doesn't work costs seconds, not a build. notarytool's own words say
    # which it is: no such profile, a refused password, a locked keychain or no network.
    CHECK="$(xcrun notarytool history --keychain-profile "$PROFILE" 2>&1)" || {
        print -u2 -r -- "$CHECK"
        fail "notarytool can't use the profile $PROFILE; what it said is above. A missing profile is saved with: xcrun notarytool store-credentials $PROFILE. Or pass --dry-run"
    }
    [[ -s "$NOTES" ]] || fail "write the release notes first: $NOTES"
    # An update signed with any other key would be refused by every installed copy.
    KEY="$(generate_keys --account "$KEY_ACCOUNT" -p 2>&1)" \
        || fail "no Sparkle key for $KEY_ACCOUNT in the Keychain ($KEY); make it once with: generate_keys --account $KEY_ACCOUNT"
    [[ "$KEY" == "$(/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' Support/Info.plist)" ]] \
        || fail "SUPublicEDKey in Support/Info.plist isn't $KEY, the public half of the Keychain's $KEY_ACCOUNT key"
fi

scripts/check.sh
OPT=-O SIGN="$DEVELOPER_ID" scripts/build.sh
APP=dist/Hashbrown.app
APPEX="$APP/Contents/PlugIns/HashbrownQuickLook.appex"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")"

# The version is written in three places; a release where they disagree would report the wrong one somewhere.
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APPEX/Contents/Info.plist")" == "$VERSION" \
    && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APPEX/Contents/Info.plist")" == "$BUILD" ]] \
    || fail "Support/QuickLookInfo.plist isn't version $VERSION ($BUILD), as Support/Info.plist is"
COMMIT="$(/usr/libexec/PlistBuddy -c 'Print :HashbrownGitCommit' "$APP/Contents/Info.plist")" || fail "the app doesn't say which commit it's built from"
[[ "$("$APP/Contents/Helpers/hashbrown" --version)" == "hashbrown $VERSION ($COMMIT)" ]] \
    || fail "hashbrown --version (Sources/HashbrownCLI/main.swift) isn't $VERSION ($COMMIT), as the app's Info.plist is"
(( DRY )) || [[ "$COMMIT" == "$(git rev-parse HEAD)" ]] || fail "the app is built from $COMMIT, not the commit checked out"

codesign --verify --deep --strict --verbose=2 "$APP"
for f in "$APP" "$APP"/Contents/**/*(.ND); do   # every piece of code, so nothing unsigned by us slips in
    [[ "$f" == "$APP" || "$(file -b "$f")" == Mach-O* ]] || continue
    INFO="$(codesign -dv "$f" 2>&1)"
    [[ "$INFO" == *"flags=0x10000(runtime)"* && "$INFO" == *"TeamIdentifier=$TEAM"* && "$INFO" == *Timestamp=* ]] \
        || fail "$f: signature lacks the hardened runtime, Team ID $TEAM or a secure timestamp"
    [[ "$(codesign -d --entitlements - --xml "$f" 2>/dev/null)" != *get-task-allow* ]] || fail "$f: get-task-allow would fail notarization"
done
# Finder loads the preview only from a sandboxed extension.
[[ "$(codesign -d --entitlements - --xml "$APPEX" 2>/dev/null)" == *com.apple.security.app-sandbox* ]] \
    || fail "the Quick Look extension isn't sandboxed"
print "Signed with $DEVELOPER_ID"

NOTARY=()
notarize() {   # $1: the file to submit, $2: the name to log it under if not its own; returns only when Apple's answer is Accepted
    local name="${2:-${1:t}}" id notary_status sent=0
    xcrun notarytool submit "$1" --keychain-profile "$PROFILE" --wait --output-format json \
        > "dist/$name.notary.json" 2> "dist/$name.notary.err" || sent=$?
    id="$(plutil -extract id raw "dist/$name.notary.json" 2>/dev/null)" || id=""
    notary_status="$(plutil -extract status raw "dist/$name.notary.json" 2>/dev/null)" || notary_status=""
    if [[ -z "$id" ]]; then   # it never got as far as a submission: no network, a refused login, a file it won't take
        cat "dist/$name.notary.err" "dist/$name.notary.json" >&2
        fail "notarytool couldn't submit $name (it exited $sent); what it said is above"
    fi
    xcrun notarytool log "$id" --keychain-profile "$PROFILE" "dist/$name.notary-log.json" || true
    print -r -- "notarization of $name: ${notary_status:-no answer} ($id)"
    [[ "$notary_status" == Accepted ]] \
        || fail "notarization of $name: ${notary_status:-no answer} (notarytool exited $sent), see dist/$name.notary-log.json and dist/$name.notary.err"
    NOTARY+=("$name $id")
}
gatekeeper() {   # $@: spctl arguments; Gatekeeper must accept the item as notarized Developer ID
    local verdict
    verdict="$(spctl --assess -vvv "$@" 2>&1)" || fail "Gatekeeper rejected: $verdict"
    print -r -- "$verdict"
    [[ "$verdict" == *"source=Notarized Developer ID"* ]] || fail "not accepted as notarized: $verdict"
}

# The app gets its own ticket, so a copy dragged out of the disk image opens on a Mac that's offline.
if (( ! DRY )); then
    ditto -c -k --keepParent "$APP" dist/Hashbrown.zip
    notarize dist/Hashbrown.zip
    xcrun stapler staple "$APP"
    xcrun stapler validate "$APP"
    gatekeeper --type execute "$APP"
fi

# The disk image gets the release's name only once everything below has passed, so one that failed on the
# way is never left looking like something to upload.
DMG="dist/Hashbrown-$VERSION.dmg"
UNFINISHED="dist/Hashbrown-$VERSION.unfinished.dmg"
mkdir dist/dmg
ditto "$APP" dist/dmg/Hashbrown.app
ln -s /Applications dist/dmg/Applications
hdiutil create -volname Hashbrown -srcfolder dist/dmg -format UDZO -o "$UNFINISHED" >/dev/null
codesign --sign "$DEVELOPER_ID" --timestamp "$UNFINISHED"
codesign --verify --verbose=2 "$UNFINISHED"

if (( DRY )); then
    mv "$UNFINISHED" "dist/Hashbrown-$VERSION-dry-run.dmg"
    print "Dry run: dist/Hashbrown-$VERSION-dry-run.dmg is signed but not notarized. Never ship it."
    exit 0
fi

notarize "$UNFINISHED" "${DMG:t}"
xcrun stapler staple "$UNFINISHED"
xcrun stapler validate "$UNFINISHED"
gatekeeper --type open --context context:primary-signature "$UNFINISHED"

# Sparkle's feed, one item: the stapled disk image's EdDSA signature, its download on GitHub Releases and the
# release notes. It's published as docs/appcast.xml in the public repository, which GitHub Pages serves at SUFeedURL.
mkdir dist/updates
cp "$UNFINISHED" "dist/updates/${DMG:t}"
cp "$NOTES" "dist/updates/${DMG:t:r}.md"
generate_appcast --account "$KEY_ACCOUNT" --maximum-deltas 0 --embed-release-notes \
    --download-url-prefix "https://github.com/tommyent/hashbrown/releases/download/v$VERSION/" \
    --link "https://tommyent.github.io/hashbrown/" dist/updates
APPCAST="$(<dist/updates/appcast.xml)"
MINOS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$APP/Contents/Info.plist")"
for want in "<sparkle:version>$BUILD</sparkle:version>" "<sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>" \
    "<sparkle:minimumSystemVersion>$MINOS</sparkle:minimumSystemVersion>" \
    "url=\"https://github.com/tommyent/hashbrown/releases/download/v$VERSION/${DMG:t}\"" \
    "length=\"$(stat -f %z "$UNFINISHED")\"" "sparkle:edSignature="; do
    [[ "$APPCAST" == *"$want"* ]] || fail "appcast lacks $want"
done
mv "$UNFINISHED" "$DMG"
# The same disk image under a name that doesn't change, for the README's link to the latest release's download
# (releases/latest/download/Hashbrown.dmg). Upload both; Sparkle's feed keeps the versioned name.
LATEST=dist/Hashbrown.dmg
cp "$DMG" "$LATEST"
cmp -s "$DMG" "$LATEST" || fail "$LATEST isn't the same bytes as $DMG"

(cd dist && shasum -a 256 "${DMG:t}" > "${DMG:t}.sha256")
cat > dist/manifest.txt <<EOF
version: $VERSION ($BUILD)
commit: $COMMIT
sha256: $(cut -d' ' -f1 "$DMG.sha256")  ${DMG:t}
identity: $DEVELOPER_ID
team: $TEAM
notary: ${(j:, :)NOTARY}
appcast: dist/updates/appcast.xml (EdDSA key: $KEY_ACCOUNT)
latest: ${LATEST:t}, the same bytes as ${DMG:t}
built on: macOS $(sw_vers -productVersion), $(xcodebuild -version | tr '\n' ' ')SDK $(xcrun --sdk macosx --show-sdk-version), $(uname -m)
EOF
cat dist/manifest.txt
print "release: $DMG"
