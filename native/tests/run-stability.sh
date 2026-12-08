#!/bin/sh
set -eu
ASCEND_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$ASCEND_ROOT"
. "$ASCEND_ROOT/scripts/swift-cache.sh"
mkdir -p target/native-tests
xcrun swiftc -O -warnings-as-errors -swift-version 5 -parse-as-library \
  -module-cache-path "$SWIFT_MODULE_CACHE" -target arm64-apple-macosx13.0 \
  -framework SwiftUI -framework AppKit -framework AVFoundation -framework Vision -framework ImageIO \
  native/Sources/EngineProcess.swift native/Sources/FocusGate.swift native/Sources/SessionMotion.swift native/Sources/Store.swift native/Sources/Models.swift \
  native/Sources/Localization.swift native/Sources/English.swift native/Sources/ProfileAvatar.swift \
  native/Sources/AIIntent.swift native/Sources/AIContext.swift native/Sources/AIService.swift native/Sources/ChatGPTAuth.swift native/Sources/AITransport.swift native/Sources/AIRequestWire.swift native/Sources/AIParallelPlan.swift \
  native/Sources/AIProtocol.swift native/Sources/AIConversation.swift \
  native/Sources/PresenceGate.swift native/Sources/FacePresenceDetector.swift native/Sources/CameraPresenceCapture.swift native/Sources/PresenceMonitor.swift \
  native/Sources/Appearance.swift native/Sources/WorkspaceScrolling.swift native/Sources/WorkspacePolishState.swift native/tests/StabilityTests.swift \
  -o target/native-tests/StabilityTests
target/native-tests/StabilityTests /usr/bin/python3 native/tests/FakeEngine.py target/ASCEND.iconset/icon_256x256.png
python3 native/tests/bridge_smoke.py
