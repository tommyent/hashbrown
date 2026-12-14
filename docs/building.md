# Build from source

macOS 14.0 or later. Apple silicon. The app and Quick Look extension both build that way.

```sh
scripts/check.sh    # Core tests, then the app's page and editing checks
scripts/build.sh    # dist/Hashbrown.app, a debug build signed ad hoc
swift run hashbrown # Build and run the command-line tool on its own
open dist/Hashbrown.app
```

To run part of the app checks:

```sh
scripts/check.sh --only checkUndo                 # one app check, or several, by name
scripts/check.sh --build-only app-checks          # build the app checks' binary without running it
OPT=-O scripts/check.sh --only checkPerformance   # time Select All and typing on a 1 MB page
```

`scripts/build.sh` compiles the app and records the Git commit in it. `dist/Hashbrown.app/Contents/Helpers/hashbrown --version` shows that commit, with `-dirty` when the app’s files had uncommitted changes. `swift build` builds the Core library and command-line tool. The app bundle includes the legacy Quick Look extension. Open Hashbrown once to register it. **Settings → Quick Look** shows its status and offers **Repair Quick Look**. See [Finder preview compatibility](features.md#preview-in-finder).

The source repository includes [a sample page](../Examples/welcome.md).
