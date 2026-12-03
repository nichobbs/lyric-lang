#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# jvm-imported-iface-impl-e2e.sh - `impl FlagStore for X`, with `FlagStore` the
# Lyric interface of another project package named without a qualifier, must
# compile as a Lyric interface impl, not a JDK interface impl: a method
# returning `slice[T]` has the erased `[Ljava/lang/Object;` descriptor, and the
# first call through the interface must not be an AbstractMethodError
# (#9069 item 2).  Runs the fixture on the JVM, through the AST path and
# through `--via-tir`.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/jvm-imported-iface-impl-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d "${TMPDIR:-/tmp}/jvm-imported-iface-impl.XXXXXX")"
trap 'rm -rf "$work"' EXIT
cp -r scripts/ci/jvm-imported-iface-impl-project "$work/p"
cd "$work/p"

for mode in --no-via-tir --via-tir; do
  "$lyric_bin" build --manifest lyric.toml --target jvm "$mode" -o "$work/out.jar" > /dev/null 2> "$work/err.txt" || {
    cat "$work/err.txt"
    echo "::error::jvm $mode: build failed"
    exit 1
  }
  java -jar "$work/out.jar" > "$work/out.txt" 2> "$work/err.txt" || {
    cat "$work/err.txt"
    echo "::error::jvm $mode: run failed"
    exit 1
  }
  diff -u <(printf '7\n') "$work/out.txt" || {
    echo "::error::jvm $mode: wrong output"
    exit 1
  }
  echo "jvm imported iface impl ($mode): ok"
done
