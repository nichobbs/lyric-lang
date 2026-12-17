#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# msil-via-tir-restored-byref-e2e.sh - a strict package calls the by-reference members of a restored generic record (D1491).
#
# `Box[T]` declares a body method with an `inout` receiver (`set`), body methods with an `inout` and an `out` parameter, and
# generic extension functions (`Box.take`, `Box.takeOut`) with an `inout` and an `out` parameter.  The application calls each
# through method syntax and through the type at two instantiations (Int, String): it builds without a fallback and prints what the
# AST build prints.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/msil-via-tir-restored-byref-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d "${TMPDIR:-/tmp}/msil-via-tir-restored-byref.XXXXXX")"
trap 'rm -rf "$work"' EXIT
cp -r scripts/ci/msil-via-tir-restored-byref "$work/p"
cd "$work/p"

# The AST baseline: the library and the application without the typed IR.
LYRIC_MSIL_TIR_STRICT=0 "$lyric_bin" build --manifest lib/lyric.toml --target dotnet --no-via-tir >/dev/null
mkdir -p "$work/ast"
LYRIC_MSIL_TIR_STRICT=0 "$lyric_bin" build --manifest app/lyric.toml --target dotnet --no-via-tir -o "$work/ast/ByrefApp.dll" >/dev/null
cp lib/bin/ByrefLib.dll "$work/ast/"
(cd "$work/ast" && dotnet exec ByrefApp.dll > "$work/ast.out")

# Strict: no fallback in either package.
rm -rf lib/bin app/lyric.lock
LYRIC_MSIL_VIA_TIR=1 LYRIC_MSIL_TIR_STRICT=1 "$lyric_bin" build --manifest lib/lyric.toml --target dotnet 2> "$work/lib.census.txt" >/dev/null || {
  cat "$work/lib.census.txt"
  echo "::error::the library does not build in strict mode"
  exit 1
}
mkdir -p "$work/tir"
LYRIC_MSIL_VIA_TIR=1 LYRIC_MSIL_TIR_STRICT=1 "$lyric_bin" build --manifest app/lyric.toml --target dotnet -o "$work/tir/ByrefApp.dll" \
  2> "$work/app.census.txt" >/dev/null || {
  cat "$work/app.census.txt"
  echo "::error::the application does not build in strict mode"
  exit 1
}
cp lib/bin/ByrefLib.dll "$work/tir/"
(cd "$work/tir" && dotnet exec ByrefApp.dll > "$work/tir.out")
cat "$work/lib.census.txt" "$work/app.census.txt"
diff -u "$work/ast.out" "$work/tir.out"
printf '40 40 40 40 40\nz z z z z\n' | diff -u - "$work/tir.out"
if grep -h '^  fallback:' "$work/lib.census.txt" "$work/app.census.txt"; then
  echo "::error::a strict package kept a function on the AST path"
  exit 1
fi
echo "msil via-TIR restored byref e2e: ok"
