#!/bin/sh
set -eu
ASCEND_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$ASCEND_ROOT"
. "$ASCEND_ROOT/scripts/swift-cache.sh"
mkdir -p target/native-tests
xcrun swiftc -O -warnings-as-errors -swift-version 5 -parse-as-library \
  -module-cache-path "$SWIFT_MODULE_CACHE" -target arm64-apple-macosx13.0 \
  -framework SwiftUI -framework AppKit -framework QuartzCore -framework Metal \
  native/Sources/Models.swift native/Sources/Localization.swift native/Sources/English.swift \
  native/Sources/SessionMotion.swift native/Sources/OrbMetalRenderer.swift native/Sources/FocusOrb.swift \
  native/tests/OrbLifecycleTests.swift -o target/native-tests/OrbLifecycleTests
target/native-tests/OrbLifecycleTests
