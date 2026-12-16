#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# package-cycle-e2e.sh: packages of one project that import each other are
# `B0020` (docs/20, D1460) on every target: the build fails, names both
# packages, writes no output and prints no panic or stack text.
#
#   bash scripts/ci/package-cycle-e2e.sh [target...]   (default: dotnet jvm)
# LYRIC_BIN overrides the binary (default: the AOT build for BUILD_CONFIG).
# ---------------------------------------------------------------------------
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::lyric binary not found at $lyric_bin" >&2
  exit 1
fi
targets=("$@")
if [ ${#targets[@]} -eq 0 ]; then targets=(dotnet jvm); fi
fixture="$REPO_ROOT/lyric-compiler/lyric/testdata/reject/package_cycle"
fail=0
for t in "${targets[@]}"; do
  work="$(mktemp -d)"
  cp -R "$fixture/." "$work/"
  if out="$("$lyric_bin" build --manifest "$work/lyric.toml" --target "$t" 2>&1)"; then
    echo "FAIL: a package cycle built on $t"; fail=1; rm -rf "$work"; continue
  fi
  if ! echo "$out" | grep -q 'error\[B0020\].*CycA.*CycB\|error\[B0020\].*CycB.*CycA'; then
    echo "FAIL: $t: expected error[B0020] naming CycA and CycB, got:"; echo "$out"; fail=1
  elif [ -n "$(find "$work" -name '*.dll' -o -name '*.jar' -o -name '*.exe' 2>/dev/null | head -1)" ]; then
    echo "FAIL: $t: a refused cycle wrote an output"; fail=1
  elif echo "$out" | grep -qiE 'panic|exception|^[[:space:]]+at [A-Za-z]'; then
    echo "FAIL: $t: the output has panic or stack text:"; echo "$out"; fail=1
  else
    echo "PASS: a package cycle is B0020 on $t"
  fi
  rm -rf "$work"
done
exit $fail
