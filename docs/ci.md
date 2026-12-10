# CI and release builds

Run `./scripts/run-ci.sh all` on an Apple Silicon Mac. Individual groups are `rust`, `build`, `swift`, `integration`, and `stability`. Local groups run sequentially; GitHub jobs use isolated checkouts. The aggregate `macOS app` check includes Rust, MSRV, build, Swift, integration and stability results.

Rust is pinned to 1.100.1 in `rust-toolchain.toml`; CI also tests the declared MSRV with `cargo +1.90.0 test --workspace --locked`. GitHub Actions use full upstream commit IDs. macOS jobs select the macos-26 runner generation and `/Applications/Xcode_27.2.app/Contents/Developer`. If that Xcode installation is unavailable on the hosted runner, the job fails instead of silently selecting another SDK. Local validation used Xcode 27.2 (27B52), Swift 6.4.2, arm64, deployment target macOS 13.0. Hosted execution and macOS 13 runtime acceptance remain separate checks.

CMake and optional ccache come from the runner; their actual versions are recorded in the build manifest, and compiler/SDK/tool versions participate in the Whisper cache key. These tools and runner image updates remain controlled but mutable inputs; bit-for-bit reproducibility is not claimed. The pinned Whisper commit, checkout verification, patch restoration, Cargo.lock and `--locked` are retained.

`assets/Version.json` defines the product release, bundle version, build and IPC protocol. `scripts/check-version.py` checks the plist against it. Rust's independent engine version stays 0.10.1. `ascend-engine --version` reports all identities without opening a profile. Builds embed `BuildManifest.json`; `scripts/verify-artifact.py <app>` checks the executable, plist, helper and manifest. The app rejects an incompatible reported IPC protocol.

The release workflow verifies the exact product version against the tag and creates a **draft**. Beta tags remain explicitly ad-hoc signed and not notarized. Stable tags require the protected `release` environment and these secrets:

- `DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_P12_PASSWORD`, `DEVELOPER_ID_IDENTITY` (a Developer ID Application identity).
- `NOTARY_APPLE_ID`, `APPLE_TEAM_ID`, `NOTARY_PASSWORD` (app-specific password).

Stable packaging requires `ASCEND_RELEASE_MODE=stable`, `ASCEND_CODESIGN_IDENTITY` and `ASCEND_NOTARY_PROFILE`. The workflow creates a temporary keychain, signs nested executables/helper before the outer app with hardened runtime and timestamps, then deletes signing material. `package-release.sh` notarizes and staples the app, packages it, notarizes/staples the DMG, verifies the extracted ZIP, signatures, Gatekeeper assessment, manifest, architecture and checksums before replacing deliverables. No publication is automatic; the release remains a draft. Missing credentials or rejection fail the job. Local development builds remain available without Developer ID.

Before stable distribution, perform a clean quarantined download/install and upgrade on minimum/current supported macOS, verify permissions and notification helper identity, and complete the runtime matrix in the beta implementation report. No real notarization or stable release was performed during this change.

For an isolated native UI check, use `ASCEND.app/Contents/MacOS/ASCEND --isolated-ui-test --data-dir <temporary-directory>`. This skips account credential reads, legacy chat migration and AI model loading. Supply `-appearance light` or `-appearance dark` as launch arguments to inspect themes without changing the saved preference. Only synthetic profiles should be used.
