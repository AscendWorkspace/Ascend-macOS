<p align="center">
  <img src="docs/logo.png" width="112" alt="Ascend logo">
</p>

<h1 align="center">Ascend for macOS</h1>

<p align="center">
  Turn effort into experience. Turn experience into growth.
</p>

<p align="center">
  A local-first workspace for personal development, deliberate practice, and skill progression.
</p>

<p align="center">
  <a href="https://github.com/AscendWorkspace/Ascend-macOS/actions/workflows/ci.yml"><img src="https://github.com/AscendWorkspace/Ascend-macOS/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-555555?style=flat-square" alt="macOS 13 or later">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-555555?style=flat-square" alt="Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--only-555555?style=flat-square" alt="GPL-3.0-only"></a>
</p>

<p align="center">
  <strong><a href="#installation">Download for macOS</a></strong>
  &nbsp;·&nbsp;
  <a href="#features">Features</a>
  &nbsp;·&nbsp;
  <a href="https://github.com/AscendWorkspace/Ascend-macOS/issues">Feedback</a>
</p>

<p align="center">
  <img src="docs/Ascend · GitHub README showcase.png" width="900" alt="Ascend Today dashboard on macOS">
</p>

## About

Ascend brings together skill development, goal management, focused practice, and personal analytics in a single native macOS application.

Inspired by RPG progression systems, Ascend turns real-world effort into experience points, connects everyday actions to long-term goals, and makes progress visible over time. Its interface is designed as a quiet workspace rather than a game.

Define what you want to learn, break it down into quests, practice consistently, and reflect on your progress. Your character develops as your real-world skills develop.

## Features

| | |
| :--- | :--- |
| **Skill progression** | Build personal skill trees, earn XP, level up, and define relationships between skills. |
| **Quests** | Break goals into actionable tasks and milestones with dependencies that also respond to daily quest completion. |
| **Every day quests** | Set recurring skill quests for every day, indefinitely or for a fixed number of days; completion resets at local midnight, earns 1 XP × difficulty (up to 4 XP per day across recurring quests), and contributes to priority-weighted discipline over the last 28 days. Past commitments retain their recorded priority and completion; changes to an existing day’s commitment take effect the next day. Shortening a recurring quest never prevents completion of today’s recorded obligation; the new end takes effect at local midnight. Paused quests must be returned to the plan before starting or logging time. |
| **Focus sessions** | Track deliberate practice with configurable focus rules and optional camera-based presence detection. On macOS 27.3+, a running or paused session can appear as a native Live Activity in the menu bar. |
| **Balance & analytics** | Review practice time, experience, discipline, and development across different periods. |
| **Journal** | Record reflections and keep a history of your personal development, with multi-selection for deleting entries. |
| **AI assistant** | Get contextual assistance with planning and quest creation. |
| **Voice input** | Dictate AI prompts using integrated Whisper speech recognition. |
| **Local-first storage** | Keep your core progress in a local SQLite database with backup, import, and export capabilities. |

Ascend supports English and Russian and uses native SwiftUI and AppKit interfaces. Use Cmd+T to add items where available; select and drag across skills, quests, or journal entries to delete them with confirmation (lists scroll automatically near their edges), or press Esc to cancel selection. Deleting quests with saved progress retains them as closed records, preserving sessions and earned XP. Deleting a skill with history or dependencies archives it and closes its quests without erasing progress or references. Daily quests completed today appear in Closed until the next local day. The AI context separates finite work totals from recurring daily workload. AI quest plans use the same Rust mutation and validation rules as manual edits, with atomic confirmation and history preservation.

## Installation

**Requirements:** macOS 13 Ventura or later, Apple Silicon (arm64).

1. Check the [official Ascend website](https://ascendapps.tech/) for availability. Continue only when a verified download is listed.
2. Download `Ascend-macOS-arm64.dmg`.
3. Open the disk image and drag `ASCEND.app` into Applications.
4. Launch Ascend.

A ZIP archive and SHA-256 checksums can also be distributed through the official website. GitHub hosts the client source, not new binary releases.

> **Beta notice:** Ascend is under active development. Development or beta builds may be ad-hoc signed and not notarized by Apple, so Gatekeeper may show a security warning. Back up your data regularly when using pre-release builds.

## Build from source

Use an Apple Silicon Mac with Xcode command-line tools, Rust, Python 3, and CMake installed. `ccache` is optional.

This repository contains the Swift macOS client. The Rust engine lives in the separate private `ascend-engine` repository. A complete build requires authorized access to that source checkout; cloning the public repository alone is sufficient only for client development and client-only tests.

```sh
# Place the two independent checkouts side by side:
#   ascend-engine/   (private checkout)
#   Ascend-macOS/    (this repository)
cd Ascend-macOS
./scripts/run.sh
```

Set `ASCEND_ENGINE_DIR` if the private checkout is elsewhere. The build compiles the helper into `target/release/ascend-engine` and embeds it inside `ASCEND.app`. No submodule, private repository URL, or credentials are required in the public repository. Existing macOS profiles keep their original Application Support path. The 0.9.0-beta.1 development build (bundle 0.9.0, build 34) uses Engine 0.12.0 and IPC protocol 2. The first open upgrades SQLite v1 to v2 and saves a recovery copy. Back up your profile before upgrading. See [build checks and recovery](docs/ci.md).

Use Xcode 27.3 or later to include the native Live Activity extension. Older SDKs build without it. On older macOS releases, between sessions, or if Live Activities are disabled or dismissed, Ascend keeps its existing menu bar item. Clicking the Live Activity opens the app's dashboard; session controls remain available there. For testing the extension, quit any running Ascend instance, build with `./scripts/build-app.sh`, then launch the app bundle with `open dist/ASCEND.app`.

If Rust is not installed, run `./scripts/setup.sh` to prepare a local toolchain. The build downloads and compiles the bundled Whisper engine. `./scripts/build-app.sh` builds `dist/ASCEND.app` without launching it.

```sh
# Client-only tests (no private engine required)
./scripts/run-ci.sh swift
# Full local verification (private engine required)
./scripts/run-ci.sh all
```

Before packaging a website release, the maintainer records the reviewed private engine commit in `assets/EngineRevision` and commits the client changes. Both checkouts must be clean. For the current beta candidate, follow the [distribution checklist](docs/ci.md) and run the following in a release environment.

```sh
export ASCEND_RELEASE_MODE=beta
./scripts/run-ci.sh all
./scripts/package-release.sh
```

The local scripts sign, notarize and package DMG/ZIP when configured for a stable release. The manifest records both source commits, the engine version, and the IPC protocol version. Upload only the resulting release files from `dist/` to the official website. Public CI runs client-only checks; it does not fetch private code, upload app artifacts or create GitHub Releases. Engine CI belongs to the private repository.

## Contributing & feedback

The Ascend macOS client is an open-source project in active development. Feedback from people interested in personal development, learning, productivity, and knowledge management is especially welcome.

- Report a bug or suggest a feature through [GitHub Issues](https://github.com/AscendWorkspace/Ascend-macOS/issues).
- For larger changes, open an issue before submitting a pull request so the scope can be discussed.
- When reporting a bug, include the app version, macOS version, and steps to reproduce it. Remove personal data and credentials from logs or screenshots.

For other Ascend projects and future platform development, visit [AscendWorkspace](https://github.com/AscendWorkspace).

## License

The source in this repository is licensed under the [GNU General Public License, version 3 only](LICENSE) (GPL-3.0-only).

See [COPYRIGHT](COPYRIGHT) for copyright information. Third-party components remain subject to their respective licenses.

---

<p align="center">
  <sub>Built for those who choose to grow.</sub>
</p>
