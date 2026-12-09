#!/bin/sh
set -eu
ASCEND_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$ASCEND_ROOT"
. "$ASCEND_ROOT/scripts/swift-cache.sh"
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
BUNDLE="$OUT/AI Tests.app/Contents"
mkdir -p "$BUNDLE/MacOS" "$BUNDLE/Resources"
cp assets/Info.plist "$BUNDLE/"
plutil -replace CFBundleIdentifier -string com.ascend.ai-tests "$BUNDLE/Info.plist"
cp -R native/Resources/*.lproj "$BUNDLE/Resources/"
swiftc -module-cache-path "$SWIFT_MODULE_CACHE" -D ASCEND_LEGACY_ROUTING_TESTS -swift-version 5 -warnings-as-errors -strict-concurrency=complete -target arm64-apple-macosx13.0 \
  native/Sources/Localization.swift native/Sources/English.swift native/Sources/Models.swift \
  native/Sources/AIProtocol.swift native/Sources/AIIntent.swift native/Sources/AIConversation.swift native/Sources/AIContext.swift native/Sources/AITransport.swift native/Sources/AIRequestWire.swift native/Sources/AIParallelPlan.swift \
  native/Sources/WhisperAudio.swift native/Sources/WhisperDictation.swift native/tests/AIProtocolTests.swift -o "$BUNDLE/MacOS/ASCEND"
"$BUNDLE/MacOS/ASCEND"
# Exercise OAuth's separate completed items without requiring live credentials.
swiftc -module-cache-path "$SWIFT_MODULE_CACHE" -D ASCEND_LEGACY_ROUTING_TESTS -swift-version 5 -warnings-as-errors -strict-concurrency=complete -target arm64-apple-macosx13.0 \
  native/Sources/Localization.swift native/Sources/English.swift native/Sources/Models.swift \
  native/Sources/AIProtocol.swift native/tests/AIStreamCompatibilityTests.swift -o "$OUT/ai-stream-tests"
"$OUT/ai-stream-tests"
# Context/route regression tests (no OAuth credentials or network needed).
swiftc -module-cache-path "$SWIFT_MODULE_CACHE" -D ASCEND_LEGACY_ROUTING_TESTS -swift-version 5 -warnings-as-errors -strict-concurrency=complete -target arm64-apple-macosx13.0 \
  native/Sources/Localization.swift native/Sources/English.swift native/Sources/Models.swift \
  native/Sources/AIProtocol.swift native/Sources/AIIntent.swift native/Sources/AIContext.swift \
  native/tests/AIDialogueContextTests.swift -o "$OUT/ai-dialogue-context-tests"
"$OUT/ai-dialogue-context-tests"

# Guard the app-owned chat against accidental cancellation by the panel.
swiftc -module-cache-path "$SWIFT_MODULE_CACHE" -D ASCEND_LEGACY_ROUTING_TESTS -swift-version 5 -warnings-as-errors -strict-concurrency=complete \
  native/Sources/Localization.swift native/Sources/English.swift native/Sources/Models.swift \
  native/Sources/AIProtocol.swift native/Sources/AIIntent.swift native/Sources/AIContext.swift \
  native/Sources/AIRequestWire.swift native/Sources/AIParallelPlan.swift native/tests/AIOptimizationTests.swift -o "$OUT/ai-optimization-tests"
"$OUT/ai-optimization-tests" ${ASCEND_AI_BENCHMARK_STATE:+"$ASCEND_AI_BENCHMARK_STATE"}
python3 native/tests/ai_panel_lifecycle.py

# Verify the production proposal/receipt wiring.
python3 native/tests/ai_proposal_regressions.py

# Shared workspace scrolling and hidden version gesture.
swiftc -module-cache-path "$SWIFT_MODULE_CACHE" -D ASCEND_LEGACY_ROUTING_TESTS -swift-version 5 -warnings-as-errors -target arm64-apple-macosx13.0 \
  native/Sources/WorkspacePolishState.swift native/tests/WorkspacePolishTests.swift -o "$OUT/workspace-polish-tests"
"$OUT/workspace-polish-tests"
python3 native/tests/workspace_polish.py
