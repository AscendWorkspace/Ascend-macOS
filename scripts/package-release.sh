#!/bin/sh
# Package an already-built, signed application. No source changes or rebuilds.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
DIST="$ROOT/dist"
APP="$DIST/ASCEND.app"
ZIP=Ascend-macOS-arm64.zip
DMG=Ascend-macOS-arm64.dmg
if [ ! -d "$APP" ]; then
    echo 'Build ASCEND.app first: ./scripts/build-app.sh' >&2
    exit 1
fi
plutil -lint "$APP/Contents/Info.plist"
codesign --verify --deep --strict "$APP"
for binary in "$APP/Contents/MacOS/ASCEND" "$APP/Contents/MacOS/ascend-engine" "$APP/Contents/MacOS/whisper-cli" "$APP/Contents/Helpers/ASCEND Notifications.app/Contents/MacOS/ASCEND-Notifications"; do
    if [ "$(lipo -archs "$binary")" != arm64 ]; then
        echo "Expected arm64 binary: $binary" >&2
        exit 1
    fi
done
WORK=$(mktemp -d "$DIST/.release.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -p "$WORK/staging" "$WORK/zip-check"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$WORK/$ZIP"
ditto -x -k "$WORK/$ZIP" "$WORK/zip-check"
codesign --verify --deep --strict "$WORK/zip-check/ASCEND.app"
ditto "$APP" "$WORK/staging/ASCEND.app"
ln -s /Applications "$WORK/staging/Applications"
hdiutil create -volname Ascend -srcfolder "$WORK/staging" -format UDZO "$WORK/$DMG"
hdiutil verify "$WORK/$DMG"
(
    cd "$WORK"
    shasum -a 256 "$DMG" "$ZIP" > SHA256SUMS.txt
    shasum -a 256 -c SHA256SUMS.txt
)
# Replace previous packages only after verification succeeds.
for file in "$DMG" "$ZIP" SHA256SUMS.txt; do
    mv -f "$WORK/$file" "$DIST/$file"
done
printf 'Release packages ready in %s\n' "$DIST"
