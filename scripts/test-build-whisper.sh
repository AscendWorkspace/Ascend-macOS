#!/bin/sh
# Offline regression test for source cache recovery; CMake is stubbed.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
WORK=$(mktemp -d)
WORK=$(cd "$WORK" && pwd -P)
trap 'rm -rf "$WORK"' EXIT
UPSTREAM="$WORK/upstream"
TEST_ROOT="$WORK/project"
APP="$WORK/ASCEND.app"
mkdir -p "$UPSTREAM" "$TEST_ROOT/scripts" "$TEST_ROOT/target" "$APP/Contents/MacOS" "$WORK/bin"
mkdir -p "$UPSTREAM/examples" "$TEST_ROOT/scripts/patches"
cp "$ROOT/scripts/patches/whisper-stb-vorbis-offset.patch" "$TEST_ROOT/scripts/patches/"
cat > "$UPSTREAM/examples/stb_vorbis.c" <<'VORBIS'
static int set_file_offset(stb_vorbis *f, unsigned int loc)
{
   #ifndef STB_VORBIS_NO_PUSHDATA_API
   if (f->push_mode) return 0;
   #endif
   f->eof = 0;
   if (USE_MEMORY(f)) {
      if (f->stream_start + loc >= f->stream_end || f->stream_start + loc < f->stream_start) {
         f->stream = f->stream_end;
         f->eof = 1;
         return 0;
      }
   }
}
VORBIS
git -C "$UPSTREAM" init -q
printf 'test source\n' > "$UPSTREAM/CMakeLists.txt"
printf 'license\n' > "$UPSTREAM/LICENSE"
git -C "$UPSTREAM" add .
git -C "$UPSTREAM" -c user.name=Test -c user.email=test@example.invalid commit -qm test
git -C "$UPSTREAM" tag v1.9.6
COMMIT=$(git -C "$UPSTREAM" rev-parse HEAD)
sed -e "s/^COMMIT=.*/COMMIT=$COMMIT/" -e "s|https://github.com/ggml-org/whisper.cpp.git|file://$UPSTREAM|" \
    "$ROOT/scripts/build-whisper.sh" > "$TEST_ROOT/scripts/build-whisper.sh"
cat > "$WORK/bin/cmake" <<'CMAKE'
#!/bin/sh
set -eu
if [ "$1" = '--build' ]; then
    test "${FAIL_BUILD:-0}" = 0 || exit 1
    mkdir -p "$2/bin"
    printf '#!/bin/sh\nexit 0\n' > "$2/bin/whisper-cli"
    chmod +x "$2/bin/whisper-cli"
elif [ "$1" = '-S' ]; then
    launcher=$(command -v ccache || true)
    c=0; cxx=0
    for arg in "$@"; do
        [ "$arg" != "-DCMAKE_C_COMPILER_LAUNCHER=$launcher" ] || c=1
        [ "$arg" != "-DCMAKE_CXX_COMPILER_LAUNCHER=$launcher" ] || cxx=1
    done
    [ "$c" = 1 ] && [ "$cxx" = 1 ] || exit 1
    grep -Fq 'if (loc >= (size_t) (f->stream_end - f->stream_start))' "$2/examples/stb_vorbis.c"
fi
CMAKE
# A stub launcher verifies that the optional cache is passed to CMake.
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/ccache"
chmod +x "$WORK/bin/cmake" "$WORK/bin/ccache"
export PATH="$WORK/bin:$PATH"
SRC="$TEST_ROOT/target/whisper-v1.9.6"
BUILD="$TEST_ROOT/target/whisper-build-v1.9.6"
run() { sh "$TEST_ROOT/scripts/build-whisper.sh" "$APP"; }
# Reproduce the original failure: nonempty destination without CMakeLists.txt.
mkdir -p "$SRC" "$BUILD"
printf 'unrelated\n' > "$TEST_ROOT/target/keep"
printf 'broken\n' > "$SRC/partial"
printf 'stale\n' > "$BUILD/stale"
run
[ ! -e "$SRC/partial" ] && [ ! -e "$BUILD/stale" ] && [ -f "$TEST_ROOT/target/keep" ]
[ "$(git -C "$SRC" rev-parse HEAD)" = "$COMMIT" ]
[ -x "$APP/Contents/MacOS/whisper-cli" ]
git -C "$SRC" diff --quiet HEAD --
# Failure must restore the pristine pinned source too.
if (FAIL_BUILD=1 run); then
    echo 'Expected the stubbed build to fail.' >&2
    exit 1
fi
git -C "$SRC" diff --quiet HEAD --
# Recover an applied patch left by an interrupted build.
git -C "$SRC" apply "$ROOT/scripts/patches/whisper-stb-vorbis-offset.patch"
# A second run should reuse the validated source and build directories.
printf 'reuse\n' > "$BUILD/reuse"
run
[ -f "$BUILD/reuse" ]
# A source tree with CMakeLists but no .git is invalid too.
rm -rf "$SRC/.git"
run
[ -d "$SRC/.git" ] && [ ! -e "$BUILD/reuse" ]
# A dirty checkout must not be used, even if it is at the pinned commit.
printf 'modified\n' >> "$SRC/CMakeLists.txt"
run
git -C "$SRC" diff --quiet HEAD --
[ -z "$(git -C "$SRC" status --porcelain --untracked-files=all)" ]
# An incorrect commit must be rejected/replaced.
printf 'wrong\n' > "$SRC/wrong"
git -C "$SRC" add wrong
git -C "$SRC" -c user.name=Test -c user.email=test@example.invalid commit -qm wrong
run
[ "$(git -C "$SRC" rev-parse HEAD)" = "$COMMIT" ] && [ ! -e "$SRC/wrong" ]
echo 'Whisper cache recovery tests passed.'
