#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# jvm-skip-ast-mono-e2e.sh - the default JVM build, which skips the AST
# monomorphiser for strict packages, against the build that keeps it
# (docs/70 phase 4b part 21, D1406; the MSIL twin is D1383).
#
# A strict package lowers every function from the typed IR, where `Lyric.Tir.Mono`
# makes the instances (`pipeSkipsAstMono`).  `LYRIC_JVM_TIR_STRICT=0` turns strict mode
# and the skip off, so the AST monomorphiser runs and a function stays on the AST path
# when the typed IR does not take it.  Every fixture of scripts/ci/jvm-via-tir/ builds
# both ways, and the default build must print on stdout what the other prints.
#
# Usage: bash scripts/ci/jvm-skip-ast-mono-e2e.sh [path/to/lyric]
# ---------------------------------------------------------------------------
set -uo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo"
lyric_bin="${1:-${LYRIC_BIN:-./bin/lyric}}"
out="$(mktemp -d "${TMPDIR:-/tmp}/jvm-skip-ast-mono.XXXXXX")"
trap 'rm -rf "$out"' EXIT

# Fixtures whose AST baseline (`LYRIC_JVM_TIR_STRICT=0`) is itself wrong at run time, so only the default build is checked here (its output is pinned by
# jvm-via-tir-e2e.sh): `exposedmethods` calls a generic from an `exposed record` method, which the AST monomorphiser does not specialise.
AST_BASELINE_WRONG=" exposedmethods "

# `externjar` calls a class from a jar named in `LYRIC_FFI_JARS` (D1434), and `externprimarrays` and `externprimreturns` a host interface from another (D1435);
# the jars are built here from their sources (needs a JDK: `javac`, `jar`), the way jvm-via-tir-e2e.sh does.
mkdir -p "$out/externjar-classes" "$out/externprim-classes"
javac -d "$out/externjar-classes" scripts/ci/jvm-via-tir/externjar/Box.java
jar cf "$out/externjar.jar" -C "$out/externjar-classes" .
javac -d "$out/externprim-classes" scripts/ci/jvm-via-tir/externprim/*.java
jar cf "$out/externprim.jar" -C "$out/externprim-classes" .
export LYRIC_FFI_JARS="$out/externjar.jar:$out/externprim.jar"

export lyric_bin out AST_BASELINE_WRONG

check_fixture() { # check_fixture <path to fixture>
  local f="$1" n
  n="$(basename "$f" .l)"
  local base="$out/$n.base.jar" skip="$out/$n.skip.jar"
  if ! env -u LYRIC_JVM_TIR_CENSUS_FILE "$lyric_bin" build --target jvm --via-tir "$f" -o "$skip" > "$out/$n.skip.log" 2>&1; then
    echo "::error::$n does not build by default (the AST monomorphiser skipped)"
    grep -E "error|fallback:" "$out/$n.skip.log" | head -5
    return 1
  fi
  if ! env -u LYRIC_JVM_TIR_CENSUS_FILE LYRIC_JVM_TIR_STRICT=0 "$lyric_bin" build --target jvm --via-tir "$f" -o "$base" > "$out/$n.base.log" 2>&1; then
    echo "::error::$n does not build with LYRIC_JVM_TIR_STRICT=0 (the AST monomorphiser kept)"
    return 1
  fi
  if [[ "$AST_BASELINE_WRONG" == *" $n "* ]]; then
    return 0
  fi
  # Stdout only: a panic's stack trace names the AST and typed IR paths' lines differently, and is not what the fixture is about.
  timeout 120 java -jar "$base" > "$out/$n.base.out" 2> /dev/null
  timeout 120 java -jar "$skip" > "$out/$n.skip.out" 2> /dev/null
  if ! diff -u "$out/$n.base.out" "$out/$n.skip.out" > "$out/$n.diff"; then
    echo "::error::$n prints different output without the AST monomorphiser"
    head -20 "$out/$n.diff"
    return 1
  fi
  return 0
}
export -f check_fixture

fixtures=(scripts/ci/jvm-via-tir/*.l)
if printf '%s\n' "${fixtures[@]}" | xargs -P "${JVM_SKIP_AST_MONO_JOBS:-4}" -n 1 bash -c 'check_fixture "$0"'; then
  echo "skip-ast-mono: ${#fixtures[@]} fixture(s) print the same with and without the AST monomorphiser"
else
  echo "::error::jvm-skip-ast-mono-e2e failed"
  exit 1
fi
