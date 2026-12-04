<p align="center"><img src="docs/brand/app-icon.png" alt="Receipts app icon" width="112" height="112"></p>

<h1 align="center">Receipts</h1>

<p align="center">Your day of AI coding work, printed as a receipt from local Claude Code, Codex, Grok, and Antigravity history.</p>

<p align="center"><a href="docs/features.md">All features</a> · <a href="docs/">Docs</a> · <a href="docs/building.md">Build from source</a></p>

<a href="docs/screenshots/printed-receipt.jpg"><img src="docs/screenshots/receipt-hero.jpg" alt="A printed receipt made from the app's synthetic demo history, with work grouped by project and source" width="100%"></a>

## Features

| Daily receipt | Source filters | Dashboard |
| --- | --- | --- |
| [![Demo receipt with tasks grouped by project](docs/screenshots/thumbs/day-receipt.jpg)](docs/screenshots/day-receipt.jpg) | [![Demo receipt filtered to Codex](docs/screenshots/thumbs/source-filter.jpg)](docs/screenshots/source-filter.jpg) | [![Demo dashboard with session totals and hourly activity](docs/screenshots/thumbs/dashboard.jpg)](docs/screenshots/dashboard.jpg) |
| Tasks by project, with hourly activity. | See one coding tool at a time. | View a day, seven days, or the month to date. |

Copy a project's tasks, save a selectable PDF, or print the day. The dashboard saves PDF statements too. Receipts reads local history; [review titles and project names before sharing](docs/privacy.md).

[See every feature →](docs/features.md)

## Install

There is no published binary download yet. To build the app:

1. Select a full Xcode installation with Icon Composer support.
2. Run `zsh scripts/build.sh` from this repository.
3. Open `dist/Receipts.app`.

Tested on macOS 26.5.1, 27.2, and 27.3 on Apple silicon. [Build and release details](docs/building.md).

## Docs

[Features](docs/features.md) · [Privacy and local history](docs/privacy.md) · [Command line](docs/cli.md) · [Build and release](docs/building.md) · [Verification](docs/verification.md)

## Project

Built with SwiftUI, AppKit, Core Text, and SQLite; no third-party packages. No license file has been published.
