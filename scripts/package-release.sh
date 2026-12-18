#!/bin/sh
# Package an already-built, signed application. No source changes or rebuilds.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
MODE=${ASCEND_RELEASE_MODE:-development}
case "${GITHUB_REF_NAME:-}" in v*-*) ;; v*) MODE=stable ;; esac
export ASCEND_RELEASE_MODE="$MODE"
./scripts/release-gate.sh "$MODE"
DIST="$ROOT/dist"
APP="$DIST/ASCEND.app"
ZIP=Ascend-macOS-arm64.zip
DMG=Ascend-macOS-arm64.dmg
if [ ! -d "$APP" ]; then
    echo 'Build ASCEND.app first: ./scripts/build-app.sh' >&2
    exit 1
fi
python3 scripts/verify-artifact.py "$APP"
python3 scripts/verify-privacy.py "$APP"
plutil -lint "$APP/Contents/Info.plist"
codesign --verify --deep --strict "$APP"
for binary in "$APP/Contents/MacOS/ASCEND" "$APP/Contents/MacOS/ascend-engine" "$APP/Contents/MacOS/whisper-cli" "$APP/Contents/Helpers/ASCEND Notifications.app/Contents/MacOS/ASCEND-Notifications"; do
    if [ "$(lipo -archs "$binary")" != arm64 ]; then
        echo "Expected arm64 binary: $binary" >&2
        exit 1
    fi
done
WIDGET="$APP/Contents/PlugIns/ASCENDLiveActivity.appex"
if [ -d "$WIDGET" ]; then
    plutil -lint "$WIDGET/Contents/Info.plist"
    if [ "$(lipo -archs "$WIDGET/Contents/MacOS/ASCENDLiveActivity")" != arm64 ]; then
        echo 'Expected arm64 Live Activity extension' >&2
        exit 1
    fi
fi
WORK=$(mktemp -d "$DIST/.release.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -p "$WORK/staging" "$WORK/zip-check"
notarize() {
    ASCEND_NOTARY_LOG="$DIST/notarization-$(basename "$1").json"
    if [ -n "${ASCEND_NOTARY_KEYCHAIN:-}" ]; then
        xcrun notarytool submit "$1" --keychain-profile "$ASCEND_NOTARY_PROFILE" --keychain "$ASCEND_NOTARY_KEYCHAIN" --wait --output-format json > "$ASCEND_NOTARY_LOG" || true
    else
        xcrun notarytool submit "$1" --keychain-profile "$ASCEND_NOTARY_PROFILE" --wait --output-format json > "$ASCEND_NOTARY_LOG" || true
    fi
    if ! python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get("status") == "Accepted" else 1)' "$ASCEND_NOTARY_LOG"; then
        ASCEND_SUBMISSION=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("id", ""))' "$ASCEND_NOTARY_LOG" 2>/dev/null || true)
        if [ -n "$ASCEND_SUBMISSION" ]; then
            if [ -n "${ASCEND_NOTARY_KEYCHAIN:-}" ]; then
                xcrun notarytool log "$ASCEND_SUBMISSION" --keychain-profile "$ASCEND_NOTARY_PROFILE" --keychain "$ASCEND_NOTARY_KEYCHAIN" "$DIST/notarization-$ASCEND_SUBMISSION.json" || true
            else
                xcrun notarytool log "$ASCEND_SUBMISSION" --keychain-profile "$ASCEND_NOTARY_PROFILE" "$DIST/notarization-$ASCEND_SUBMISSION.json" || true
            fi
        fi
        echo 'Notarization did not succeed; diagnostic JSON is preserved in dist.' >&2
        return 1
    fi
}
if [ "$MODE" = stable ]; then
    codesign -dv --verbose=4 "$APP" 2>&1 | /usr/bin/grep 'Authority=Developer ID Application:'
    codesign -dv --verbose=4 "$APP" 2>&1 | /usr/bin/grep 'flags=.*runtime'
    ditto -c -k --sequesterRsrc --keepParent "$APP" "$WORK/notary.zip"
    notarize "$WORK/notary.zip"
    xcrun stapler staple "$APP"
    xcrun stapler validate "$APP"
    spctl --assess --type execute --verbose=2 "$APP"
fi
ditto -c -k --sequesterRsrc --keepParent "$APP" "$WORK/$ZIP"
ditto -x -k "$WORK/$ZIP" "$WORK/zip-check"
codesign --verify --deep --strict "$WORK/zip-check/ASCEND.app"
ditto "$APP" "$WORK/staging/ASCEND.app"
ln -s /Applications "$WORK/staging/Applications"
hdiutil create -volname Ascend -srcfolder "$WORK/staging" -format UDZO "$WORK/$DMG"
hdiutil verify "$WORK/$DMG"
if [ "$MODE" = stable ]; then
    codesign --force --timestamp --sign "$ASCEND_CODESIGN_IDENTITY" "$WORK/$DMG"
    notarize "$WORK/$DMG"
    xcrun stapler staple "$WORK/$DMG"
    xcrun stapler validate "$WORK/$DMG"
    codesign --verify --strict "$WORK/$DMG"
    xcrun stapler validate "$WORK/zip-check/ASCEND.app"
    spctl --assess --type execute --verbose=2 "$WORK/zip-check/ASCEND.app"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$WORK/$DMG"
fi
python3 scripts/verify-artifact.py "$WORK/zip-check/ASCEND.app"
(
    cd "$WORK"
    shasum -a 256 "$DMG" "$ZIP" > SHA256SUMS.txt
    shasum -a 256 -c SHA256SUMS.txt
)
# Replace previous packages only after verification succeeds.
cp "$APP/Contents/Resources/BuildManifest.json" "$WORK/manifest.json"
for file in "$DMG" "$ZIP" SHA256SUMS.txt manifest.json; do
    mv -f "$WORK/$file" "$DIST/$file"
done
printf 'Release packages ready in %s\n' "$DIST"
