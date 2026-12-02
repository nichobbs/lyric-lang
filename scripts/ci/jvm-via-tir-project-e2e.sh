#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# jvm-via-tir-project-e2e.sh - a two-package project built with `--via-tir`
# on the JVM (docs/70 phase 4b, D990): the TIR of every package is built over
# one interner and monomorphised once, so a generic of one package called from
# another is lowered from TIR in the calling package.  Requires the output of
# the AST lowering, the output the program is specified to print, and no
# fallback in either project package.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/jvm-via-tir-project-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d "${TMPDIR:-/tmp}/jvm-via-tir-project.XXXXXX")"
trap 'rm -rf "$work"' EXIT
cp -r scripts/ci/jvm-via-tir-project "$work/p"
cd "$work/p"

"$lyric_bin" build --manifest lyric.toml --target jvm --no-via-tir -o "$work/ast.jar" >/dev/null
"$lyric_bin" build --manifest lyric.toml --target jvm --via-tir -o "$work/tir.jar" 2> "$work/census.txt" >/dev/null
cat "$work/census.txt"
java -jar "$work/ast.jar" > "$work/ast.out"
java -jar "$work/tir.jar" > "$work/tir.out"
diff -u "$work/ast.out" "$work/tir.out"
printf '4\na\n7\n11\n13\n22\n' | diff -u - "$work/tir.out"
for pkg in XLib XApp; do
  grep -q "^jvm via-TIR bundled $pkg: \([0-9]*\) of \1 functions" "$work/census.txt" || grep -q "^jvm via-TIR: \([0-9]*\) of \1 functions" "$work/census.txt" || {
    echo "::error::$pkg has a TIR fallback"
    exit 1
  }
done
if grep -E '^  (bundled )?fallback: (XLib|XApp)' "$work/census.txt"; then
  echo "::error::a project package has a TIR fallback"
  exit 1
fi
echo "jvm via-TIR project e2e: ok"
