# CI and release builds

Run from the root of the repository on an Apple Silicon Mac with Xcode command-line tools, Rust, Python 3 and CMake installed. `ccache` is optional locally (`brew install ccache`).

```sh
./scripts/run-ci.sh all
./scripts/package-release.sh
(cd dist && shasum -a 256 -c SHA256SUMS.txt)
```

Individual groups: `rust`, `build`, `swift`, `integration`, `stability`. The `all` command runs the same groups sequentially to avoid races in a shared local build directory; CI runs them in isolated jobs. Existing optimized test builds and the full signed app build are retained. The stability group includes the bridge smoke test. The integration and stability jobs independently build the release engine and the stability job generates its icon fixture. The `macOS app` summary job preserves the existing check name and fails if any of the four macOS groups fails. Keep both `Rust` and `macOS app` required if using branch protection.

CI caches Rust per job and source hash, Swift modules per SDK/compiler/checkout path, and Whisper C/C++ objects via ccache. The first run may be cold; use step timings and ccache statistics to compare later runs. No source-change filters skip tests.

The Release workflow runs all checks for a pushed version tag, downloads the app artifact from that run, verifies the version against `CFBundleShortVersionString`, packages and verifies the DMG/ZIP and creates a **draft** release with the three assets. It will not overwrite an existing release. To use it, merge the changes into the release branch, update `assets/Info.plist` as needed, and push a tag such as `v0.8.0-beta.1`. Then edit the draft notes and publish manually. A normal CI run still provides the original `ASCEND-macos` tar artifact. The automated release is ad-hoc signed, not notarized. Local Developer ID builds can use the existing signing configuration; notarization remains a separate step.

`package-release.sh` verifies the source app and extracted ZIP signatures, checks arm64 binaries, verifies the disk image and writes SHA-256 checksums. Before publication, also mount the DMG, install the app on a test Mac and verify first-launch behavior. `codesign --verify` does not mean Gatekeeper will accept an unnotarized download.
