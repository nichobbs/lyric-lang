#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# jvm-skip-ast-mono-e2e.sh - the JVM build with the AST monomorphiser skipped
# for strict packages (docs/70 phase 4b part 20, D1395).
#
# `LYRIC_JVM_SKIP_AST_MONO=1` is an interim, opt-in switch (default off; it is
# not a user-facing option and goes away when the skip becomes the default for
# strict packages, tracked in the removal issue named in D1395).  This script
# keeps the path tested until then: every fixture of scripts/ci/jvm-via-tir/
# builds with the switch (strict mode on) and prints on stdout what its build
# without the switch prints, except the fixtures named in KNOWN_BLOCKED, each
# of which is a prerequisite of making the switch the default.  A blocked
# fixture that builds is an error: take it off the list.
#
# Usage: bash scripts/ci/jvm-skip-ast-mono-e2e.sh [path/to/lyric]
# ---------------------------------------------------------------------------
set -uo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo"
lyric_bin="${1:-${LYRIC_BIN:-./bin/lyric}}"
out="$(mktemp -d "${TMPDIR:-/tmp}/jvm-skip-ast-mono.XXXXXX")"
trap 'rm -rf "$out"' EXIT

# D1395: shapes that still need the AST copies.  morelower: a module value that calls a generic `@externTarget` wrapper
# (`Std.EnvironmentHost.newConcurrentMap`); structtostring_generic: a call of the structural renderer of a generic type from an instance.
KNOWN_BLOCKED=" morelower structtostring_generic "

export lyric_bin out KNOWN_BLOCKED

check_fixture() { # check_fixture <path to fixture>
  local f="$1" n
  n="$(basename "$f" .l)"
  local base="$out/$n.base.jar" skip="$out/$n.skip.jar"
  if ! env -u LYRIC_JVM_TIR_CENSUS_FILE LYRIC_JVM_SKIP_AST_MONO=1 "$lyric_bin" build --target jvm --via-tir "$f" -o "$skip" > "$out/$n.skip.log" 2>&1; then
    if [[ "$KNOWN_BLOCKED" == *" $n "* ]]; then
      echo "skip-ast-mono: $n is a known blocker (D1395)"
      return 0
    fi
    echo "::error::$n builds without LYRIC_JVM_SKIP_AST_MONO but not with it"
    grep -E "error|fallback:" "$out/$n.skip.log" | head -5
    return 1
  fi
  if [[ "$KNOWN_BLOCKED" == *" $n "* ]]; then
    echo "::error::$n is listed in KNOWN_BLOCKED but builds with LYRIC_JVM_SKIP_AST_MONO: take it off the list"
    return 1
  fi
  if ! env -u LYRIC_JVM_TIR_CENSUS_FILE "$lyric_bin" build --target jvm --via-tir "$f" -o "$base" > "$out/$n.base.log" 2>&1; then
    echo "::error::$n does not build without the switch either"
    return 1
  fi
  # Stdout only: a panic's stack trace names the AST and typed IR paths' lines differently, and is not what the fixture is about.
  timeout 120 java -jar "$base" > "$out/$n.base.out" 2> /dev/null
  timeout 120 java -jar "$skip" > "$out/$n.skip.out" 2> /dev/null
  if ! diff -u "$out/$n.base.out" "$out/$n.skip.out" > "$out/$n.diff"; then
    echo "::error::$n prints different output with LYRIC_JVM_SKIP_AST_MONO"
    head -20 "$out/$n.diff"
    return 1
  fi
  return 0
}
export -f check_fixture

fixtures=(scripts/ci/jvm-via-tir/*.l)
if printf '%s\n' "${fixtures[@]}" | xargs -P "${JVM_SKIP_AST_MONO_JOBS:-4}" -n 1 bash -c 'check_fixture "$0"'; then
  echo "skip-ast-mono: ${#fixtures[@]} fixture(s) checked with the switch"
else
  echo "::error::jvm-skip-ast-mono-e2e failed"
  exit 1
fi
