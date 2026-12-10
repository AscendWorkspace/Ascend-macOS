#!/bin/sh
set -eu
ASCEND_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ASCEND_ROOT"
. "$ASCEND_ROOT/scripts/swift-cache.sh"
mkdir -p target
swift -module-cache-path "$SWIFT_MODULE_CACHE" scripts/icon.swift target/ASCEND.iconset assets/ascend-logo-white.svg
swift -module-cache-path "$SWIFT_MODULE_CACHE" scripts/icon.swift target/ASCEND-light.iconset assets/ascend-logo-black.svg
