#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# package-cycle-e2e.sh: packages of one project that import each other are
# `B0020` (docs/20, D1460, D1479) on every path that compiles a project's
# packages together: `build`, `run`, `test`, `check` and `prove` with
# `--manifest`, on each target (`check` and `prove` support dotnet and the JVM
# only).  Each refusal names every package of the cycle exactly once, even
# when a package has several files, writes no output and prints no panic or
# stack text.  Workspace members and dependencies are built through
# `buildProject`, the same front ends.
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
fixtures="$REPO_ROOT/lyric-compiler/lyric/testdata/reject"
fail=0

# refused <what> <fixture> <expected-names-regex> <command...>: the command fails, reports B0020 naming every package of the cycle
# once, leaves no output and prints no panic or stack text.
refused() {
  local what="$1" fx="$2" names="$3"
  shift 3
  local work out n
  work="$(mktemp -d)"
  cp -R "$fixtures/$fx/." "$work/"
  if out="$("$@" --manifest "$work/lyric.toml" 2>&1)"; then
    echo "FAIL: $what: a package cycle was accepted"; fail=1; rm -rf "$work"; return
  fi
  if ! echo "$out" | grep -q 'B0020'; then
    echo "FAIL: $what: expected B0020, got:"; echo "$out"; fail=1
  else
    for n in $names; do
      if [ "$(echo "$out" | grep 'error\[B0020\]' | sed 's/^[A-Za-z0-9_.]*: //' | grep -o "\b$n\b" | wc -l)" -ne 1 ]; then
        echo "FAIL: $what: the B0020 report does not name $n exactly once:"; echo "$out"; fail=1
      fi
    done
  fi
  if [ -n "$(find "$work" -name '*.dll' -o -name '*.jar' -o -name '*.exe' 2>/dev/null | head -1)" ]; then
    echo "FAIL: $what: a refused cycle wrote an output"; fail=1
  elif echo "$out" | grep -qiE 'panic|exception|^[[:space:]]+at [A-Za-z]'; then
    echo "FAIL: $what: the output has panic or stack text:"; echo "$out"; fail=1
  else
    echo "PASS: $what"
  fi
  rm -rf "$work"
}

for t in "${targets[@]}"; do
  refused "build: a two-package cycle is B0020 on $t" package_cycle "CycA CycB" "$lyric_bin" build --target "$t"
  refused "build: a ring through a two-file package names each package once on $t" package_cycle_multifile "RingA RingB RingC" "$lyric_bin" build --target "$t"
  refused "run: a cyclic project is B0020 on $t" package_cycle "CycA CycB" "$lyric_bin" run --target "$t"
  refused "test: a cyclic project is B0020 on $t" package_cycle_tests "CycA CycB" "$lyric_bin" test --target "$t"
  if [ "$t" != native ]; then
    refused "check: a cyclic project is B0020 on $t" package_cycle_multifile "RingA RingB RingC" "$lyric_bin" check --target "$t"
    refused "prove: a cyclic project is B0020 on $t" package_cycle_multifile "RingA RingB RingC" "$lyric_bin" prove --target "$t"
  fi
done
exit $fail
