#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
APP=$1
VERSION=v1.9.6
COMMIT=96ec4d9823e9d0211944172da35f9f29134af990
SRC="$ROOT/target/whisper-$VERSION"
BUILD="$ROOT/target/whisper-build-$VERSION"
OFFSET_PATCH="$ROOT/scripts/patches/whisper-stb-vorbis-offset.patch"
if ! command -v cmake >/dev/null 2>&1; then
    echo 'CMake is required to build the bundled Whisper engine (brew install cmake).' >&2
    exit 1
fi
# rust-cache may restore an incomplete source tree without its .git metadata.
# Never trust a cached directory solely because it contains CMakeLists.txt.
# Recover our temporary patch if a previous build was interrupted.
if [ -d "$SRC/.git" ] && git -C "$SRC" apply --reverse --check "$OFFSET_PATCH" 2>/dev/null; then
    git -C "$SRC" apply --reverse "$OFFSET_PATCH"
fi
valid_checkout() {
    [ -d "$SRC/.git" ] && [ ! -L "$SRC" ] && [ ! -L "$SRC/.git" ] &&
        [ -f "$SRC/CMakeLists.txt" ] && [ -f "$SRC/LICENSE" ] &&
        [ "$(git -C "$SRC" rev-parse --show-toplevel 2>/dev/null)" = "$(cd "$SRC" && pwd -P)" ] &&
        [ "$(git -C "$SRC" rev-parse HEAD 2>/dev/null)" = "$COMMIT" ] &&
        [ -z "$(git -C "$SRC" status --porcelain --untracked-files=all 2>/dev/null)" ] &&
        git -C "$SRC" diff --quiet HEAD --
}
if ! valid_checkout; then
    echo "Preparing pinned Whisper checkout $VERSION ($COMMIT)."
    mkdir -p "$ROOT/target"
    # Only the version-specific Whisper source and build directories are replaced.
    rm -rf -- "$SRC" "$BUILD"
    git clone --depth 1 --branch "$VERSION" https://github.com/ggml-org/whisper.cpp.git "$SRC"
fi
if ! valid_checkout; then
    echo "Whisper checkout must match the pinned commit $COMMIT and have no modified tracked files." >&2
    exit 1
fi
# Check the integer offset before forming a pointer: pointer overflow is undefined
# and Clang correctly rejects the old wraparound comparison as always false.
git -C "$SRC" apply --check "$OFFSET_PATCH"
git -C "$SRC" apply "$OFFSET_PATCH"
restore_source() { git -C "$SRC" apply --reverse "$OFFSET_PATCH"; }
trap restore_source EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
set -- -S "$SRC" -B "$BUILD" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 \
    -DBUILD_SHARED_LIBS=OFF -DGGML_NATIVE=OFF -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON \
    -DGGML_OPENMP=OFF -DGGML_BLAS=OFF -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=ON -DWHISPER_BUILD_SERVER=OFF
# Cache C/C++ compilation when available, without changing source validation.
# Explicitly clear old launchers when ccache is no longer installed.
CCACHE_LAUNCHER=$(command -v ccache || true)
set -- "$@" "-DCMAKE_C_COMPILER_LAUNCHER=$CCACHE_LAUNCHER" "-DCMAKE_CXX_COMPILER_LAUNCHER=$CCACHE_LAUNCHER"
# CMake 4 can raise Whisper's policy floor without modifying the pinned checkout.
if cmake --help-variable CMAKE_POLICY_VERSION_MINIMUM >/dev/null 2>&1; then
    set -- "$@" -DCMAKE_POLICY_VERSION_MINIMUM=3.10
fi
cmake "$@"
cmake --build "$BUILD" --config Release --target whisper-cli --parallel
install -m 755 "$BUILD/bin/whisper-cli" "$APP/Contents/MacOS/.whisper-cli.tmp"
mv -f "$APP/Contents/MacOS/.whisper-cli.tmp" "$APP/Contents/MacOS/whisper-cli"
mkdir -p "$APP/Contents/Resources/ThirdPartyLicenses"
cp "$SRC/LICENSE" "$APP/Contents/Resources/ThirdPartyLicenses/whisper.cpp.txt"
