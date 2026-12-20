#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# program-args-e2e.sh — `Std.Environment.args()` is the program's own
# arguments and nothing else, on every target (#9378).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/program-args-e2e.sh [target...]
#
# For each target (default: dotnet jvm; `native` needs clang and lyric_rt, and
# runs from native-backend-self-tests.sh) the program prints the count and the
# entries of args(), once through `lyric run prog.l a b` and once through the
# built artifact run directly (`dotnet exec`, `java -jar`, the native
# executable).  Both must print exactly the two arguments, with no leading
# entry for the program's own path, and none for a run with no arguments.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; cannot run program-args e2e" >&2
  exit 1
fi
# The runs below change directory, so the binary's path must not be relative.
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cat > "$work/prog.l" <<'LYR'
package ProgArgs

import Std.Core
import Std.Environment

func main(): Int {
  val a = args()
  println("n=" + toString(a.length))
  for s in a {
    println("arg:" + s)
  }
  0
}
LYR

targets=("$@")
if [[ ${#targets[@]} -eq 0 ]]; then
  targets=(dotnet jvm)
fi

fail=0
check() {
  local label="$1" want="$2" got="$3"
  if [[ "$got" != "$want" ]]; then
    echo "::error::$label printed:" >&2
    printf '%s\n' "$got" >&2
    echo "expected:" >&2
    printf '%s\n' "$want" >&2
    fail=1
  else
    echo "PASS: $label"
  fi
}

two=$'n=2\narg:a\narg:b'
none='n=0'
for target in "${targets[@]}"; do
  case "$target" in
    dotnet) out="$work/prog.dll"; runner=(dotnet exec "$out") ;;
    jvm) out="$work/prog.jar"; runner=(java -jar "$out") ;;
    native) out="$work/prog"; runner=("$out") ;;
    *) echo "::error::unknown target $target" >&2; exit 2 ;;
  esac
  rm -f "$out"
  got="$(cd "$work" && "$lyric_bin" run --target "$target" prog.l a b 2>/dev/null | grep -E '^(n=|arg:)' || true)"
  check "lyric run --target $target prog.l a b" "$two" "$got"
  got="$(cd "$work" && "$lyric_bin" run --target "$target" prog.l 2>/dev/null | grep -E '^(n=|arg:)' || true)"
  check "lyric run --target $target prog.l" "$none" "$got"
  "$lyric_bin" build --target "$target" "$work/prog.l" -o "$out" >/dev/null
  got="$("${runner[@]}" a b 2>/dev/null | grep -E '^(n=|arg:)' || true)"
  check "built $target artifact run with a b" "$two" "$got"
done
if [[ $fail -ne 0 ]]; then
  exit 1
fi
echo "program-args-e2e: all checks passed"
