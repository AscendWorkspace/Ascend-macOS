#!/bin/sh
set -eu
ASCEND_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$ASCEND_ROOT"
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
swiftc -swift-version 5 -warnings-as-errors -parse-as-library \
    native/Sources/SessionActivityAttributes.swift native/tests/SessionActivityTests.swift -o "$OUT/activity-tests"
"$OUT/activity-tests"
if [ "$(uname -s)" = Darwin ]; then
    . "$ASCEND_ROOT/scripts/swift-cache.sh"
    . "$ASCEND_ROOT/scripts/live-activity-sdk.sh"
    if ascend_has_live_activity_sdk; then
        swiftc -typecheck -parse-as-library -warnings-as-errors -swift-version 5 \
            -module-cache-path "$SWIFT_MODULE_CACHE" -target arm64-apple-macosx13.0 \
            -D ASCEND_LIVE_ACTIVITIES native/Sources/*.swift
        swiftc -typecheck -parse-as-library -application-extension -warnings-as-errors -swift-version 5 \
            -module-cache-path "$SWIFT_MODULE_CACHE" -target arm64-apple-macosx27.3 \
            -D ASCEND_LIVE_ACTIVITIES native/Sources/SessionActivityAttributes.swift native/LiveActivity/*.swift
    else
        echo 'Skipping ActivityKit typechecks: macOS 27.3+ SDK required.'
    fi
fi
