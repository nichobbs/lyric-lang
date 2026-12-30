#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-stdlib-wasm32-e2e.sh: a wasm32-wasi build links the prebuilt standard library (docs/76 §7).
#
#   LYRIC_BIN=<lyric> WASI_SDK_PATH=... WASMTIME=... LYRIC_RT_WASM32_PATH=... \
#     bash scripts/ci/native-stdlib-wasm32-e2e.sh
#
# Stages the wasm32 set and builds a program that imports every package of it, so a standard-library function that
# refers to a symbol the wasm32 runtime lacks fails the link, with and without `--lto`.  A set from another compiler is refused (B0070),
# which shows the build read the set.  Run by wasm32-wasi-rt-tests.sh.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
: "${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
: "${WASI_SDK_PATH:?set WASI_SDK_PATH}"
: "${WASMTIME:?set WASMTIME}"
lyric_bin="$(cd "$(dirname "$LYRIC_BIN")" && pwd)/$(basename "$LYRIC_BIN")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail() { # message, log
  [ -n "${2:-}" ] && cat "$2"
  echo "native-stdlib-wasm32-e2e: FAILED: $1" >&2
  exit 1
}

LYRIC_STD_PATH="$REPO_ROOT/lyric-stdlib/std" bash scripts/stage-native-stdlib.sh "$lyric_bin" "$work/lib" wasm32-wasip1
set_dir="$work/lib/native-std/wasm32-wasip1"
{
  echo "package All"
  echo
  for f in "$set_dir"/*.lyri; do
    echo "import $(basename "$f" .lyri)"
  done
  cat <<'LYRIC'

func main(): Int {
  println("prebuilt wasm32 " + toString(6 * 7))
  0
}
LYRIC
} > "$work/all.l"

build() {
  env -u LYRIC_STD_PATH LYRIC_NATIVE_STDLIB_DIR="$work/lib/native-std" "$lyric_bin" build "$work/all.l" \
    --target native --triple wasm32-wasi -o "$work/all.wasm" "$@" >"$work/build.log" 2>&1
}

build || fail "the build against the prebuilt set failed" "$work/build.log"
out="$("$WASMTIME" run "$work/all.wasm")"
[ "$out" = "prebuilt wasm32 42" ] || fail "the program printed '$out'"

# The set's bitcode archive links with wasm-ld's ThinLTO.
rm "$work/all.wasm"
build --lto || fail "the --lto build against the prebuilt set failed" "$work/build.log"
out="$("$WASMTIME" run "$work/all.wasm")"
[ "$out" = "prebuilt wasm32 42" ] || fail "the --lto program printed '$out'"

sed 's/^compiler = .*/compiler = "0.0.0 other"/' "$set_dir/Std.Core.native.toml" > "$work/core.toml"
cp "$work/core.toml" "$set_dir/Std.Core.native.toml"
if build; then
  fail "a set written by another compiler was accepted" "$work/build.log"
fi
grep -q 'B0070' "$work/build.log" || fail "B0070 not reported" "$work/build.log"
echo "native-stdlib-wasm32-e2e: OK"
