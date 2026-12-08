#!/bin/sh
# Source after ASCEND_ROOT has been set by the build or test script.
# Clang PCM files contain absolute module cache paths.
SWIFT_CACHE_KEY=$(printf '%s' "$ASCEND_ROOT" | shasum -a 256)
SWIFT_CACHE_KEY=${SWIFT_CACHE_KEY%% *}
SWIFT_MODULE_CACHE="${ASCEND_SWIFT_CACHE_ROOT:-$ASCEND_ROOT/target/swift-module-cache}/$SWIFT_CACHE_KEY"
mkdir -p "$SWIFT_MODULE_CACHE"
