#!/bin/sh
set -eu
ASCEND_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$ASCEND_ROOT"
ASCEND_ENGINE_DIR=$("$ASCEND_ROOT/scripts/engine-path.sh")
export ASCEND_ENGINE_DIR
. "$ASCEND_ROOT/scripts/swift-cache.sh"
mkdir -p target/native-tests
xcrun swiftc -O -warnings-as-errors -swift-version 5 -parse-as-library \
  -module-cache-path "$SWIFT_MODULE_CACHE" -target arm64-apple-macosx13.0 \
  native/Sources/Models.swift native/Sources/Localization.swift native/Sources/English.swift \
  native/Sources/SkillTreeLayout.swift native/Sources/QuestTreeScope.swift native/tests/QuestTreeTests.swift \
  -o target/native-tests/QuestTreeTests
target/native-tests/QuestTreeTests
ASCEND_ENGINE_BIN="$ASCEND_ROOT/target/release/ascend-engine" python3 "$ASCEND_ENGINE_DIR/tests/ipc/quest_tree_bridge.py"
