#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# jvm-via-tir-e2e.sh - `lyric build --target jvm --via-tir` end to end
# (docs/70 phase 4b, D930): the functions TIR covers are lowered from TIR, the
# rest stay on the AST path, and the program prints what the AST path's does.
#
# Builds scripts/ci/jvm-via-tir/scalars.l twice (plain and --via-tir), runs both
# under `java`, requires identical output, and requires the via-TIR build's
# census to report the expected functions lowered from TIR (main stays on the AST
# path until strings are lowered; every other fallback is a regression of the
# lowering, printed with its reason).
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/jvm-via-tir-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

lyric_bin="${LYRIC_BIN:-./bin/lyric}"
work="$(mktemp -d "${TMPDIR:-/tmp}/jvm-via-tir.XXXXXX")"
trap 'rm -rf "$work"' EXIT
src=scripts/ci/jvm-via-tir/scalars.l

"$lyric_bin" build --target jvm --no-via-tir "$src" -o "$work/ast.jar" >/dev/null
"$lyric_bin" build --target jvm --via-tir "$src" -o "$work/tir.jar" 2> "$work/census.txt" >/dev/null
cat "$work/census.txt"

java -jar "$work/ast.jar" > "$work/ast.out"
java -jar "$work/tir.jar" > "$work/tir.out"
diff -u "$work/ast.out" "$work/tir.out"
echo "outputs identical"

grep -q '^jvm via-TIR: 11 of 12 functions lowered from TIR' "$work/census.txt" || {
  echo "::error::expected every function of scalars.l but main to be lowered from TIR"
  exit 1
}
if [ "$(grep -c '^  fallback:' "$work/census.txt")" != 1 ]; then
  echo "::error::scalars.l should have exactly one fallback (main)"
  exit 1
fi
# The output the program is specified to print (not only equal to the AST path's).
printf '10\n20\n500\n0\n10\n7\n20\n5\nfalse\n6000000000\n6\n6.5\n3628800\n35\n15\n4\n' | diff -u - "$work/tir.out"
echo "jvm via-TIR e2e: ok"
