#!/bin/sh
set -eu
ASCEND_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ASCEND_ROOT"
. "$ASCEND_ROOT/scripts/swift-cache.sh"
./scripts/check-version.py
./scripts/release-gate.sh "${ASCEND_RELEASE_MODE:-development}"
./scripts/cargo.sh build --release --locked -p ascend-bridge
ASCEND_APP="$ASCEND_ROOT/dist/ASCEND.app"
mkdir -p "$ASCEND_APP/Contents/MacOS" "$ASCEND_APP/Contents/Resources"
. "$ASCEND_ROOT/scripts/live-activity-sdk.sh"
ASCEND_WIDGET="$ASCEND_APP/Contents/PlugIns/ASCENDLiveActivity.appex"
set --
if ascend_has_live_activity_sdk; then
    set -- -D ASCEND_LIVE_ACTIVITIES -Xlinker -weak_framework -Xlinker ActivityKit
fi
swiftc "$@" -O -warnings-as-errors -swift-version 5 -parse-as-library -module-cache-path "$SWIFT_MODULE_CACHE" \
    -target arm64-apple-macosx13.0 -framework SwiftUI -framework AppKit -framework Charts -framework UserNotifications -framework AVFoundation -framework Vision -framework ImageIO -framework Metal -framework Network -framework Security -framework Speech \
    native/Sources/*.swift -o target/ASCEND-native
rm -f "$ASCEND_APP/Contents/MacOS/ascend"
# Replace inodes instead of truncating executable pages used by a running instance.
cp target/ASCEND-native "$ASCEND_APP/Contents/MacOS/.ASCEND.$$.tmp"
mv -f "$ASCEND_APP/Contents/MacOS/.ASCEND.$$.tmp" "$ASCEND_APP/Contents/MacOS/ASCEND"
cp target/release/ascend-engine "$ASCEND_APP/Contents/MacOS/.ascend-engine.$$.tmp"
mv -f "$ASCEND_APP/Contents/MacOS/.ascend-engine.$$.tmp" "$ASCEND_APP/Contents/MacOS/ascend-engine"
cp -R native/Resources/*.lproj "$ASCEND_APP/Contents/Resources/"
cp assets/Info.plist "$ASCEND_APP/Contents/Info.plist"
# Clear any previously built extension when switching back to an older SDK.
rm -rf "$ASCEND_WIDGET"
if [ "$#" -gt 0 ]; then
    mkdir -p "$ASCEND_WIDGET/Contents/MacOS" "$ASCEND_WIDGET/Contents/Resources"
    swiftc -O -warnings-as-errors -swift-version 5 -parse-as-library -application-extension \
        -module-cache-path "$SWIFT_MODULE_CACHE" -target arm64-apple-macosx27.3 \
        -D ASCEND_LIVE_ACTIVITIES -framework SwiftUI -framework WidgetKit -framework ActivityKit \
        native/Sources/SessionActivityAttributes.swift native/LiveActivity/*.swift \
        -o "$ASCEND_WIDGET/Contents/MacOS/ASCENDLiveActivity"
    cp assets/LiveActivity.plist "$ASCEND_WIDGET/Contents/Info.plist"
    cp assets/LiveActivity.xcprivacy "$ASCEND_WIDGET/Contents/Resources/PrivacyInfo.xcprivacy"
    for version_key in CFBundleShortVersionString CFBundleVersion; do
        version_value=$(/usr/libexec/PlistBuddy -c "Print :$version_key" assets/Info.plist)
        /usr/libexec/PlistBuddy -c "Add :$version_key string $version_value" "$ASCEND_WIDGET/Contents/Info.plist"
    done
    /usr/libexec/PlistBuddy -c 'Add :NSSupportsLiveActivities bool true' "$ASCEND_APP/Contents/Info.plist"
else
    echo 'macOS SDK < 27.3: building without Live Activities (legacy menu bar only).'
fi
ASCEND_ICON=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' assets/Info.plist)
./scripts/build-icon.sh
iconutil -c icns target/ASCEND.iconset -o "$ASCEND_APP/Contents/Resources/$ASCEND_ICON"
iconutil -c icns target/ASCEND-light.iconset -o "$ASCEND_APP/Contents/Resources/ASCEND-Light.icns"
cp target/ASCEND.iconset/icon_32x32@2x.png "$ASCEND_APP/Contents/Resources/ASCEND-MenuBar.png"
rm -f "$ASCEND_APP/Contents/Resources/ASCEND.icns"
ASCEND_SENDER="$ASCEND_APP/Contents/Helpers/ASCEND Notifications.app"
mkdir -p "$ASCEND_SENDER/Contents/MacOS" "$ASCEND_SENDER/Contents/Resources"
swiftc -O -warnings-as-errors -swift-version 5 -parse-as-library -module-cache-path "$SWIFT_MODULE_CACHE" \
    -target arm64-apple-macosx13.0 -framework AppKit -framework UserNotifications \
    native/NotificationSender/main.swift native/Sources/NotificationSenderProtocol.swift \
    native/Sources/NotificationPlan.swift native/Sources/Localization.swift -o target/ASCEND-Notifications
cp target/ASCEND-Notifications "$ASCEND_SENDER/Contents/MacOS/.ASCEND-Notifications.$$.tmp"
mv -f "$ASCEND_SENDER/Contents/MacOS/.ASCEND-Notifications.$$.tmp" "$ASCEND_SENDER/Contents/MacOS/ASCEND-Notifications"
cp "$ASCEND_APP/Contents/Resources/$ASCEND_ICON" "$ASCEND_SENDER/Contents/Resources/"
cp assets/NotificationSender.xcprivacy "$ASCEND_SENDER/Contents/Resources/PrivacyInfo.xcprivacy"
cp assets/NotificationSender.plist "$ASCEND_SENDER/Contents/Info.plist"
for version_key in CFBundleShortVersionString CFBundleVersion; do
    version_value=$(/usr/libexec/PlistBuddy -c "Print :$version_key" assets/Info.plist)
    /usr/libexec/PlistBuddy -c "Add :$version_key string $version_value" "$ASCEND_SENDER/Contents/Info.plist"
done
./scripts/build-whisper.sh "$ASCEND_APP"
RESOURCES="$ASCEND_APP/Contents/Resources"
cp assets/PrivacyInfo.xcprivacy "$RESOURCES/"
cp LICENSE COPYRIGHT "$RESOURCES/ThirdPartyLicenses/"
ENGINE_DIR=$(./scripts/engine-path.sh)
(
    if ! command -v cargo >/dev/null 2>&1; then
        TOOLCHAIN=${ASCEND_TOOLCHAIN_DIR:-"$ASCEND_ROOT/.toolchain"}
        export CARGO_HOME="$TOOLCHAIN/cargo" RUSTUP_HOME="$TOOLCHAIN/rustup"
        export PATH="$CARGO_HOME/bin:$PATH"
    fi
    python3 "$ENGINE_DIR/scripts/inventory.py" "$RESOURCES/ThirdPartyLicenses" --bridge
)
python3 scripts/build-manifest.py "$ASCEND_APP"
ASCEND_SIGNING_IDENTITY=${ASCEND_CODESIGN_IDENTITY:--}
sign() {
    ASCEND_SIGN_TARGET=$1
    shift
    if [ "$ASCEND_SIGNING_IDENTITY" = "-" ]; then
        codesign --force --sign - "$ASCEND_SIGN_TARGET"
    else
        codesign --force --options runtime --timestamp --sign "$ASCEND_SIGNING_IDENTITY" "$@" "$ASCEND_SIGN_TARGET"
    fi
}
sign "$ASCEND_APP/Contents/MacOS/whisper-cli"
sign "$ASCEND_APP/Contents/MacOS/ascend-engine"
sign "$ASCEND_SENDER"
if [ -d "$ASCEND_WIDGET" ]; then
    # The widget is sandboxed even for ad-hoc development builds.
    if [ "$ASCEND_SIGNING_IDENTITY" = "-" ]; then
        codesign --force --sign - --entitlements "$ASCEND_ROOT/assets/LiveActivity.entitlements" "$ASCEND_WIDGET"
    else
        sign "$ASCEND_WIDGET" --entitlements "$ASCEND_ROOT/assets/LiveActivity.entitlements"
    fi
fi
sign "$ASCEND_APP" --entitlements "$ASCEND_ROOT/assets/ASCEND.entitlements"
codesign --verify --deep --strict "$ASCEND_APP"
python3 scripts/verify-privacy.py "$ASCEND_APP"
echo "Готово: $ASCEND_APP"
