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
  <a href="https://github.com/AscendWorkspace/Ascend-macOS/releases"><img src="https://img.shields.io/github/v/release/AscendWorkspace/Ascend-macOS?include_prereleases&style=flat-square&color=555555" alt="Release"></a>
  <a href="https://github.com/AscendWorkspace/Ascend-macOS/actions/workflows/ci.yml"><img src="https://github.com/AscendWorkspace/Ascend-macOS/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-555555?style=flat-square" alt="macOS 13 or later">
  <img src="https://img.shields.io/badge/Apple%20Silicon-arm64-555555?style=flat-square" alt="Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--only-555555?style=flat-square" alt="GPL-3.0-only"></a>
</p>

<p align="center">
  <strong><a href="https://github.com/AscendWorkspace/Ascend-macOS/releases">Download for macOS</a></strong>
  &nbsp;·&nbsp;
  <a href="#features">Features</a>
  &nbsp;·&nbsp;
  <a href="https://github.com/AscendWorkspace/Ascend-macOS/issues">Feedback</a>
</p>

<p align="center">
  <img src="docs/Ascend · GitHub README showcase.png" width="900" alt="Ascend Today dashboard and personal analytics on macOS">
</p>

## About

Ascend brings together skill development, goal management, focused practice, and personal analytics in a single native macOS application.

Inspired by RPG progression systems, Ascend turns real-world effort into experience points, connects everyday actions to long-term goals, and makes progress visible over time. Its interface is designed as a quiet workspace rather than a game.

Define what you want to learn, break it down into quests, practice consistently, and reflect on your progress. Your character develops as your real-world skills develop.

## Features

| | |
| :--- | :--- |
| **Skill progression** | Build personal skill trees, earn XP, level up, and define relationships between skills. |
| **Quests** | Break goals into actionable tasks and milestones with dependencies. |
| **Daily routines** | Organize recurring habits and track consistency. |
| **Focus sessions** | Track deliberate practice with configurable focus rules and optional camera-based presence detection. |
| **Balance & analytics** | Review practice time, experience, discipline, and development across different periods. |
| **Journal** | Record reflections and keep a history of your personal development. |
| **AI assistant** | Get contextual assistance with planning and quest creation. |
| **Voice input** | Dictate AI prompts using integrated Whisper speech recognition. |
| **Local-first storage** | Keep your core progress in a local SQLite database with backup, import, and export capabilities. |

Ascend supports English and Russian and uses native SwiftUI and AppKit interfaces.

## Installation

**Requirements:** macOS 13 Ventura or later, Apple Silicon (arm64).

1. Open the [Releases](https://github.com/AscendWorkspace/Ascend-macOS/releases) page.
2. Download `Ascend-macOS-arm64.dmg`.
3. Open the disk image and drag `ASCEND.app` into Applications.
4. Launch Ascend.

A ZIP archive and SHA-256 checksums are also provided with the public beta release.

> **Beta notice:** Ascend is under active development. The automated beta build is ad-hoc signed and not notarized by Apple, so Gatekeeper may show a security warning. Back up your data regularly when using pre-release builds. See the [beta.2 implementation report](docs/0.8.0-beta.2-implementation.md) for validation details and known limitations.

## Build from source

Use an Apple Silicon Mac with Xcode command-line tools, Rust, Python 3, and CMake installed. `ccache` is optional.

```sh
git clone https://github.com/AscendWorkspace/Ascend-macOS.git
cd Ascend-macOS

# Build and launch the application
./scripts/run.sh
```

If Rust is not installed, the repository provides `./scripts/setup.sh` to prepare a local toolchain. The build downloads and compiles the bundled Whisper engine.

To build the application bundle without launching it:

```sh
./scripts/build-app.sh
```

The resulting application is located at `dist/ASCEND.app`.

## Contributing & feedback

Ascend is an open-source project in active development. Feedback from people interested in personal development, learning, productivity, and knowledge management is especially welcome.

- Report a bug or suggest a feature through [GitHub Issues](https://github.com/AscendWorkspace/Ascend-macOS/issues).
- For larger changes, open an issue before submitting a pull request so the scope can be discussed.
- When reporting a bug, include the app version, macOS version, and steps to reproduce it. Remove personal data and credentials from logs or screenshots.

For other Ascend projects and future platform development, visit [AscendWorkspace](https://github.com/AscendWorkspace).

## License

Ascend is licensed under the [GNU General Public License, version 3 only](LICENSE) (GPL-3.0-only).

See [COPYRIGHT](COPYRIGHT) for copyright information. Third-party components remain subject to their respective licenses.

---

<p align="center">
  <sub>Built for those who choose to grow.</sub>
</p>
