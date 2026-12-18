#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# stdlib-parse-error-e2e.sh — a parse error in a stdlib source the build
# reaches is reported as its own P-code on every target that builds the
# stdlib from source, never as an I0001 cascade (#10190).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/stdlib-parse-error-e2e.sh [target...]
#
# A copy of the stdlib (`LYRIC_STD_PATH`) gains `Std.Zzprobe`, whose function
# names a local `out` (a reserved word).  A program imports it.  Default
# targets: jvm native.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; cannot run stdlib-parse-error e2e" >&2
  exit 1
fi
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp -r "$REPO_ROOT/lyric-stdlib/std" "$work/std"
cat > "$work/std/zzprobe.l" <<'LYR'
package Std.Zzprobe

import Std.Core

pub func probe(): String {
  var out = "x"
  out = out + "y"
  return out
}
LYR
cat > "$work/prog.l" <<'LYR'
package Prog

import Std.Core
import Std.Zzprobe

func main(): Int {
  println(probe())
  0
}
LYR

targets=("$@")
if [[ ${#targets[@]} -eq 0 ]]; then
  targets=(jvm native)
fi
fail=0
for target in "${targets[@]}"; do
  out="$(cd "$work" && LYRIC_STD_PATH="$work/std" "$lyric_bin" build --target "$target" prog.l -o "$work/prog.out" 2>&1 || true)"
  if grep -q "P0051" <<< "$out" && ! grep -q "I0001" <<< "$out"; then
    echo "PASS: $target reports the stdlib parse error (P0051) with no I0001"
  else
    echo "::error::--target $target did not report the stdlib source's parse error plainly:" >&2
    printf '%s\n' "$out" >&2
    fail=1
  fi
done
exit $fail
