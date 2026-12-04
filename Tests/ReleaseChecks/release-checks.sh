#!/bin/zsh
# How scripts/release.sh fails, checked without Apple: stand-ins for xcrun and spctl play a notary service
# that refuses, or accepts, and one for Sparkle's generate_keys plays the Keychain's key. Slow (each case but the
# first two runs the checks and a build), so it isn't part of scripts/check.sh. Run it after changing release.sh:
#   Tests/ReleaseChecks/release-checks.sh
# Like a release it needs a clean tree and a Developer ID identity, and its last case Sparkle's key in the
# Keychain with its public half in Support/Info.plist: Sparkle's own generate_appcast signs the feed, and it signs
# only for an app that names the key it signs with. It removes dist/ when it's done: what the last case leaves
# there has a release's name and a manifest, and none of it was notarized.
set -uo pipefail
cd "$(dirname "$0")/../.."
STUBS="$(mktemp -d)"
trap 'rm -rf "$STUBS"' EXIT

cat > "$STUBS/xcrun" <<'EOF'
#!/bin/zsh
# notarytool and stapler answer as $NOTARY_PLAY says; everything else is the real xcrun.
case "$1 ${2:-}" in
    "notarytool history")
        [[ "$NOTARY_PLAY" == bad-profile ]] && { print -u2 "Error: HTTP status code: 401. Invalid credentials. (stand-in)"; exit 1 }
        exit 0 ;;
    "notarytool submit")
        case "$NOTARY_PLAY:${3:e}" in
            submit-fails:*) print -u2 "Error: The network connection was lost. (stand-in)"; exit 1 ;;
            image-refused:dmg) print '{"id":"00000000-0000-0000-0000-000000000002","status":"Invalid"}' ;;
            *) print '{"id":"00000000-0000-0000-0000-000000000001","status":"Accepted"}' ;;
        esac ;;
    "notarytool log"|"stapler staple"|"stapler validate") ;;
    *) exec /usr/bin/xcrun "$@" ;;
esac
EOF
cat > "$STUBS/spctl" <<'EOF'
#!/bin/zsh
print "accepted (stand-in)"
print "source=Notarized Developer ID"
EOF
# Sparkle's generate_keys: the Keychain's key is the one Support/Info.plist names, or, playing wrong-key, another.
cat > "$STUBS/generate_keys" <<'EOF'
#!/bin/zsh
[[ "$NOTARY_PLAY" == wrong-key ]] && { print "c3RhbmQtaW4ga2V5IHRoYXQgbWF0Y2hlcyBub3RoaW5nIQ=="; exit 0 }
/usr/libexec/PlistBuddy -c 'Print :SUPublicEDKey' Support/Info.plist
EOF
chmod +x "$STUBS/xcrun" "$STUBS/spctl" "$STUBS/generate_keys"

FAILURES=0
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Support/Info.plist)"
RELEASE="dist/Hashbrown-$VERSION.dmg"
expect() {   # $1: what must hold, as a zsh condition; $2: what it shows
    if eval "$1"; then print "ok    $2"; else print "FAIL  $2"; print -r -- "$OUT" | tail -6; FAILURES=$((FAILURES + 1)); fi
}
play() {   # $1: what the stand-in notary does; sets OUT and CODE
    OUT="$(NOTARY_PLAY="$1" PATH="$STUBS:$PATH" scripts/release.sh 2>&1)"
    CODE=$?
}

play bad-profile
expect '(( CODE != 0 ))' "a profile notarytool can't use stops the release"
expect '[[ "$OUT" == *"Invalid credentials"* ]]' "and the release says what notarytool said, not only that the profile doesn't work"
expect '[[ "$OUT" != *"Compiling Hashbrown"* ]]' "before anything is built"

play wrong-key
expect '(( CODE != 0 ))' "a SUPublicEDKey that isn't the Keychain key's public half stops the release"
expect '[[ "$OUT" == *SUPublicEDKey*c3RhbmQt* && "$OUT" != *"Compiling Hashbrown"* ]]' "saying so, before anything is built"

play submit-fails
expect '(( CODE != 0 ))' "a submission that never reaches Apple stops the release"
expect '[[ "$OUT" == *"network connection was lost"* && "${OUT##*$'"'"'\n'"'"'}" == "release: "*Hashbrown.zip* ]]' "saying what notarytool said and which file it was"
expect '[[ -z "$(print -l dist/*.dmg(N))" ]]' "with no disk image made"

play image-refused
expect '(( CODE != 0 ))' "a refused disk image stops the release"
expect '[[ "${OUT##*$'"'"'\n'"'"'}" == "release: "*Invalid* ]]' "saying Apple's answer"
expect '[[ ! -e "$RELEASE" && ! -e dist/Hashbrown.dmg ]]' "and nothing is left under the release's names ($RELEASE, dist/Hashbrown.dmg)"

play accepts
expect '(( CODE == 0 ))' "with every answer Accepted the release finishes"
expect '[[ -s "$RELEASE" && -s "$RELEASE.sha256" && -s dist/manifest.txt ]]' "leaving the disk image, its checksum and the manifest"
expect 'cmp -s "$RELEASE" dist/Hashbrown.dmg' "and the same disk image as dist/Hashbrown.dmg, for the latest-download link"
expect '[[ -z "$(print -l dist/*unfinished*(N))" ]]' "and no half-made disk image beside them"
expect '[[ "$(<dist/updates/appcast.xml)" == *"releases/download/v$VERSION/${RELEASE:t}"*sparkle:edSignature=* ]]' "and Sparkle's feed, pointing at it, with its signature"

rm -rf dist
print
(( FAILURES == 0 )) && print "All release checks passed." || print "$FAILURES release check(s) failed."
exit $(( FAILURES > 0 ))
