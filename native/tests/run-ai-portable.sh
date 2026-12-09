#!/bin/sh
# Portable Swift 6.x/Swift 5 language-mode subset; no provider credentials.
set -eu
cd "$(dirname "$0")/../.."
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
swiftc -D ASCEND_LEGACY_ROUTING_TESTS -swift-version 5 -warnings-as-errors -strict-concurrency=complete \
  native/Sources/Localization.swift native/Sources/English.swift native/Sources/Models.swift \
  native/Sources/AIProtocol.swift native/Sources/AIIntent.swift native/Sources/AIContext.swift \
  native/tests/AIDialogueContextTests.swift -o "$OUT/ai-dialogue-context-tests"
"$OUT/ai-dialogue-context-tests"
swiftc -D ASCEND_LEGACY_ROUTING_TESTS -swift-version 5 -warnings-as-errors -strict-concurrency=complete \
  native/Sources/Localization.swift native/Sources/English.swift native/Sources/Models.swift \
  native/Sources/AIProtocol.swift native/tests/AIStreamCompatibilityTests.swift -o "$OUT/ai-stream-tests"
"$OUT/ai-stream-tests"
swiftc -D ASCEND_LEGACY_ROUTING_TESTS -swift-version 5 -warnings-as-errors -strict-concurrency=complete \
  native/Sources/Localization.swift native/Sources/English.swift native/Sources/Models.swift \
  native/Sources/AIProtocol.swift native/Sources/AIIntent.swift native/Sources/AIContext.swift \
  native/Sources/AIRequestWire.swift native/Sources/AIParallelPlan.swift native/tests/AIOptimizationTests.swift -o "$OUT/ai-optimization-tests"
"$OUT/ai-optimization-tests" ${ASCEND_AI_BENCHMARK_STATE:+"$ASCEND_AI_BENCHMARK_STATE"}
python3 native/tests/ai_panel_lifecycle.py
python3 native/tests/ai_proposal_regressions.py
swiftc -frontend -parse native/Sources/*.swift
swiftc -D ASCEND_LEGACY_ROUTING_TESTS -swift-version 5 -warnings-as-errors native/Sources/WorkspacePolishState.swift native/tests/WorkspacePolishTests.swift -o "$OUT/workspace-polish-tests"
"$OUT/workspace-polish-tests"
python3 native/tests/workspace_polish.py
