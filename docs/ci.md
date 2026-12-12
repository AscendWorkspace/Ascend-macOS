# CI and release builds

The public client workflow checks version metadata, build metadata tests and Swift tests without fetching private code. Run full local integration on Apple Silicon with Xcode 27.2 and the independent engine checkout in a sibling directory or at `ASCEND_ENGINE_DIR`. The engine pins Rust 1.100.1 and tests MSRV 1.90.0. The Mac deployment target is 13.0.

```sh
python3 scripts/check-version.py
./scripts/run-ci.sh swift
./scripts/run-ci.sh integration
./scripts/run-ci.sh stability
./native/tests/run-ai-portable.sh
./scripts/build-app.sh
python3 scripts/verify-artifact.py dist/ASCEND.app
python3 scripts/verify-privacy.py dist/ASCEND.app
./scripts/package-release.sh
```

The aggregate `./scripts/run-ci.sh all` also includes Rust and build checks. The build fixture scripts create disposable Git histories. See the [P0 test record](future%20architecture/docs/architecture/P0-verification.md) for what ran locally. For isolated startup use `dist/ASCEND.app/Contents/MacOS/ASCEND --isolated-ui-test --data-dir <private-test-directory>`. This skips account credentials, legacy chat migration and model loading. Use synthetic profiles only.

## Database recovery

Back up the profile before upgrading. Engine 0.12.0 preserves IPC 2 and profile JSON v1. It writes a separate pre-v2-UUID.sqlite3 file and SHA-256 digest in the profile directory before changing SQLite v1 to v2. Both the database and copies contain sensitive information. If opening fails, preserve the complete directory including WAL and SHM. Stop all writers. Compare the backup with the adjacent .sha256 using shasum -a 256. Restore a verified copy as ascend.sqlite3 in a new private directory without sidecars. Verify integrity and compare XP, sessions, journal and dependencies before switching. An old binary needs a v1 copy. Export later edits first whenever possible, as the recovery copy predates them.

## Distribution

Development packages are for local testing. For a beta, the owner must first record a real reviewed engine commit in assets/EngineRevision and commit the client changes. Both trees must be clean. Set `ASCEND_RELEASE_MODE=beta` for both build and packaging. Obtain the distribution and privacy decisions separately. A development signature cannot demonstrate public Gatekeeper acceptance.

Stable also requires `ASCEND_RELEASE_MODE=stable`, a Developer ID Application identity in `ASCEND_CODESIGN_IDENTITY` and `ASCEND_NOTARY_PROFILE`. Review the version and release mode together. The stable packaging path signs and checks nested binaries, notarizes and staples the app and DMG, verifies the ZIP and checks Gatekeeper. Never publish from a failed gate. Test a quarantined install and an upgrade on minimum and current macOS, including permission denial and notifications.

Check dist/manifest.json against the embedded BuildManifest.json, the two source revisions, privacy manifest, engine and SBOM. Publish only verified files to the official website using the separate site's README. Keep versioned files immutable. Change latest only after downloading and verifying the versioned DMG. No binary upload runs in public CI.
