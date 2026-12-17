#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# msil-via-tir-erased-member-e2e.sh - a strict package builds no erased member for an in-body method
# with type parameters of its own (docs/70 phase 4c part 33, D1485).
#
# `Box[T].mapTo[U]` is one method of the class `Box`1`, and `Box[U]` is another class, so the typed IR
# (`Tir.Mono`, D1320) makes an instance of it at every closed call and rewrites the call to it.  The erased
# member the AST lowering would build is called by nothing in a strict package, so the library is built
# strict without it and without a fallback (strict mode refuses the one the census would list), and a
# second package that calls the member at two instantiations (Int, String) through the library's restored
# generic layout prints what the AST build prints.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/msil-via-tir-erased-member-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d "${TMPDIR:-/tmp}/msil-via-tir-erased-member.XXXXXX")"
trap 'rm -rf "$work"' EXIT
cp -r scripts/ci/msil-via-tir-erased-member "$work/p"
cd "$work/p"

# The AST baseline: the library and the application without the typed IR.
LYRIC_MSIL_TIR_STRICT=0 "$lyric_bin" build --manifest lib/lyric.toml --target dotnet --no-via-tir >/dev/null
mkdir -p "$work/ast"
LYRIC_MSIL_TIR_STRICT=0 "$lyric_bin" build --manifest app/lyric.toml --target dotnet --no-via-tir -o "$work/ast/ErasedApp.dll" >/dev/null
cp lib/bin/ErasedLib.dll "$work/ast/"
(cd "$work/ast" && dotnet exec ErasedApp.dll > "$work/ast.out")

# Strict: no fallback in either package.
rm -rf lib/bin app/lyric.lock
LYRIC_MSIL_VIA_TIR=1 LYRIC_MSIL_TIR_STRICT=1 "$lyric_bin" build --manifest lib/lyric.toml --target dotnet 2> "$work/lib.census.txt" >/dev/null || {
  cat "$work/lib.census.txt"
  echo "::error::the library does not build in strict mode"
  exit 1
}
mkdir -p "$work/tir"
LYRIC_MSIL_VIA_TIR=1 LYRIC_MSIL_TIR_STRICT=1 "$lyric_bin" build --manifest app/lyric.toml --target dotnet -o "$work/tir/ErasedApp.dll" \
  2> "$work/app.census.txt" >/dev/null || {
  cat "$work/app.census.txt"
  echo "::error::the application does not build in strict mode"
  exit 1
}
cp lib/bin/ErasedLib.dll "$work/tir/"
(cd "$work/tir" && dotnet exec ErasedApp.dll > "$work/tir.out")
cat "$work/lib.census.txt" "$work/app.census.txt"
diff -u "$work/ast.out" "$work/tir.out"
printf '5\n1\n4/k\n5/7\n5/3\n' | diff -u - "$work/tir.out"
if grep -h '^  fallback:' "$work/lib.census.txt" "$work/app.census.txt"; then
  echo "::error::a strict package kept a function on the AST path"
  exit 1
fi
echo "msil via-TIR erased member e2e: ok"
