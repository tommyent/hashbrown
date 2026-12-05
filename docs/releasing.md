# Release a disk image

## Build a release disk image

Commit the release inputs first. The script refuses tracked changes and untracked build inputs. The script needs a Developer ID Application identity in the Keychain. Set `DEVELOPER_ID` if more than one is available. Save the default notarytool profile once with the command below. To use another profile, set `NOTARY_PROFILE` to its name.

```sh
xcrun notarytool store-credentials notary
```

Run `scripts/release.sh`. It runs `scripts/check.sh`, builds an optimized app and Quick Look extension, checks their version numbers, signs them with the hardened runtime, notarizes and staples both the app and disk image, then checks both with Gatekeeper. A missing or broken `notary` profile fails the release before the build. The outputs are `dist/Hashbrown-<version>.dmg`, `dist/Hashbrown.dmg` with the same bytes, the versioned DMG's `.sha256` checksum, `dist/updates/appcast.xml`, and `dist/manifest.txt` with the build and notarization details.

Use `scripts/release.sh --dry-run` to build a signed, unnotarized `dist/Hashbrown-<version>-dry-run.dmg`. Do not ship the dry run.

## Publish the update

Hashbrown uses Sparkle and reads its [appcast on GitHub Pages](https://tommyent.github.io/hashbrown/appcast.xml). Before publishing the appcast, create the GitHub release tagged `v<version>` (for 1.0.0, `v1.0.0`) and upload both `dist/Hashbrown-<version>.dmg` and `dist/Hashbrown.dmg` to it. The appcast's download points to the versioned file, and the download links in the README and on the site point to `Hashbrown.dmg` in the latest release. Then publish `dist/updates/appcast.xml` as `docs/appcast.xml`. The appcast entry already holds the versioned DMG's Sparkle EdDSA signature and length. Keep the Sparkle private key in the release Keychain.

After the site updates, fetch the appcast from its public URL and confirm the enclosure URL downloads the published DMG. Confirm `https://github.com/tommyent/hashbrown/releases/latest/download/Hashbrown.dmg` downloads the same bytes. Use an older installed build to check for the update.

For supporter keys, see [Issue keys](key-issuing.md).
