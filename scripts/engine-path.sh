#!/bin/sh
# Resolve an independently checked-out engine without downloading private sources.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
ENGINE=${ASCEND_ENGINE_DIR:-"$ROOT/../ascend-engine"}
case "$ENGINE" in /*) ;; *) ENGINE="$ROOT/$ENGINE" ;; esac
if [ ! -f "$ENGINE/Cargo.toml" ] || [ ! -f "$ENGINE/rust-toolchain.toml" ] || [ ! -f "$ENGINE/crates/ascend-runtime/Cargo.toml" ]; then
    echo 'Private engine checkout required at ../ascend-engine, or set ASCEND_ENGINE_DIR.' >&2
    exit 1
fi
ENGINE=$(CDPATH= cd -- "$ENGINE" && pwd -P)
case "$ENGINE/" in "$ROOT/"*) echo 'Keep the engine outside the public client repository.' >&2; exit 1 ;; esac
printf '%s\n' "$ENGINE"
