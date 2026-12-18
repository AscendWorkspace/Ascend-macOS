#!/bin/sh
# Same test groups for local development and GitHub Actions.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
run() {
    printf '\n==> %s\n' "$*"
    time "$@"
}
rust() {
    run ./scripts/cargo.sh fmt --all --check
    run ./scripts/cargo.sh clippy --workspace --all-targets --locked -- -D warnings
    run ./scripts/cargo.sh test --workspace --locked
}
build() {
    run python3 scripts/test-build-metadata.py
    run ./scripts/test-build-whisper.sh
    run ./scripts/build-app.sh
}
swift_tests() {
    run ./native/tests/run-ai.sh
    run ./native/tests/run-notifications.sh
    run ./native/tests/run-presence.sh
    run ./native/tests/run-orb.sh
    run ./native/tests/run-live-activity.sh
}
engine() {
    run ./scripts/cargo.sh build --release --locked -p ascend-bridge
}
integration() {
    engine
    run ./native/tests/run-skill-tree.sh
    run ./native/tests/run-quest-tree.sh
    run ./native/tests/run-sessions.sh
}
stability() {
    engine
    run ./scripts/build-icon.sh
    # run-stability.sh already includes bridge_smoke.py.
    engine_dir=$("$ROOT/scripts/engine-path.sh")
    run env ASCEND_ENGINE_BIN="$ROOT/target/release/ascend-engine" python3 "$engine_dir/tests/ipc/bridge_deadline_tests.py"
    run ./native/tests/run-stability.sh
}
case "${1:-all}" in
    rust) rust ;;
    build) build ;;
    swift) swift_tests ;;
    integration) integration ;;
    stability) stability ;;
    all) rust; build; swift_tests; integration; stability ;;
    *) echo "Usage: $0 [all|rust|build|swift|integration|stability]" >&2; exit 2 ;;
esac
printf '\nCI group %s passed.\n' "${1:-all}"
