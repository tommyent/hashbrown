# Build from source

macOS 14.0 or later. Apple silicon. The app and Quick Look extension both build that way.

```sh
scripts/check.sh    # Core tests, then the app's page and editing checks
scripts/build.sh    # dist/Hashbrown.app, a debug build signed ad hoc
swift run hashbrown # Build and run the command-line tool on its own
open dist/Hashbrown.app
```

`scripts/build.sh` compiles the app. `swift build` builds the Core library and command-line tool. The app bundle includes the legacy Quick Look extension. Open Hashbrown once to register it. **Settings → Quick Look** shows its status and offers **Repair Quick Look**. See [Finder preview compatibility](features.md#preview-in-finder).

The source repository includes [a sample page](../Examples/welcome.md).
