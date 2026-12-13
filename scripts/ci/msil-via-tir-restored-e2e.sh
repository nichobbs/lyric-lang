#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# msil-via-tir-restored-e2e.sh - a program that uses a restored package's generics is lowered
# from TIR on dotnet (docs/70 phase 5b part 4, D1348, D1349).  The library is built to its own
# DLL first, so the application reads it back through its interface and contract metadata:
#   - the members of a restored generic record (`Box[T].get`) and of a restored generic interface
#     (`Holder[T].twice`, a default method) are called through the closed instantiation of the
#     receiver's type;
#   - a carried generic that reaches a private generic helper of its package (`consume` -> `drain`) and
#     the construction checker of a type with an invariant (`newTank`) is specialised in the
#     consumer together with the helper.
# The output equals the AST lowering's and the specified one, and the census lists no fallback other
# than the AST middle end's own copies of the generics (`no TIR body`).  A generic interface of another
# package of the same build (D1350) is checked the same way.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/msil-via-tir-restored-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d "${TMPDIR:-/tmp}/msil-via-tir-restored.XXXXXX")"
trap 'rm -rf "$work"' EXIT
cp -r scripts/ci/msil-via-tir-restored "$work/p"
cd "$work/p"

"$lyric_bin" build --manifest lib/lyric.toml --target dotnet >/dev/null
for mode in ast tir; do
  flag="--no-via-tir"
  [ "$mode" = tir ] && flag="--via-tir"
  mkdir -p "$work/$mode"
  "$lyric_bin" build --manifest app/lyric.toml --target dotnet "$flag" -o "$work/$mode/RestoredApp.dll" \
    2> "$work/$mode.census.txt" >/dev/null || {
    cat "$work/$mode.census.txt"
    echo "::error::the $mode build failed"
    exit 1
  }
  cp lib/bin/RestoredLib.dll "$work/$mode/"
  (cd "$work/$mode" && dotnet exec RestoredApp.dll > "$work/$mode.out")
done
cat "$work/tir.census.txt"
diff -u "$work/ast.out" "$work/tir.out"
printf '3\n7\nq\n4\n5\n9\n6\nn=3\n3\nn=6\n6\ne:hi\n' | diff -u - "$work/tir.out"
if grep '^  fallback:' "$work/tir.census.txt" | grep -v 'no TIR body'; then
  echo "::error::the application has a TIR fallback other than the AST middle end's copies"
  exit 1
fi

# A generic interface declared in another package of the same build (D1350).
cd "$work/p"
cp -r "$REPO_ROOT/scripts/ci/msil-via-tir-bundle-generics" "$work/bg"
for mode in ast tir; do
  flag="--no-via-tir"
  [ "$mode" = tir ] && flag="--via-tir"
  mkdir -p "$work/bg-$mode"
  "$lyric_bin" build --manifest "$work/bg/lyric.toml" --target dotnet "$flag" -o "$work/bg-$mode/BundleGenerics.dll" \
    2> "$work/bg-$mode.census.txt" >/dev/null || {
    cat "$work/bg-$mode.census.txt"
    echo "::error::the bundle $mode build failed"
    exit 1
  }
  (cd "$work/bg-$mode" && dotnet exec BundleGenerics.dll > "$work/bg-$mode.out")
done
cat "$work/bg-tir.census.txt"
diff -u "$work/bg-ast.out" "$work/bg-tir.out"
printf '4\n5\n9\n' | diff -u - "$work/bg-tir.out"
if grep '^  fallback:' "$work/bg-tir.census.txt" | grep -v 'no TIR body'; then
  echo "::error::the two-package build has a TIR fallback other than the AST middle end's copies"
  exit 1
fi
echo "msil via-TIR restored generics e2e: ok"
