#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# msil-via-tir-project-e2e.sh - a two-package project built with `--via-tir`
# on dotnet (docs/70 phase 4c, D975): the TIR of every package is monomorphised
# once, so a generic of one package called from another, at a type of either, is
# lowered from TIR into the declaring package's `__TirInstances` class.  Requires
# the output of the AST lowering, the output the program is specified to print,
# and no fallback in either project package other than the AST middle end's own
# copies of the generics (which have no TIR body).
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/msil-via-tir-project-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d "${TMPDIR:-/tmp}/msil-via-tir-project.XXXXXX")"
trap 'rm -rf "$work"' EXIT
cp -r scripts/ci/msil-via-tir-project "$work/p"
cd "$work/p"

mkdir -p "$work/ast" "$work/tir"
"$lyric_bin" build --manifest lyric.toml --target dotnet --no-via-tir -o "$work/ast/MsilViaTirProject.dll" >/dev/null
"$lyric_bin" build --manifest lyric.toml --target dotnet --via-tir -o "$work/tir/MsilViaTirProject.dll" 2> "$work/census.txt" >/dev/null
cat "$work/census.txt"
(cd "$work/ast" && dotnet exec MsilViaTirProject.dll > "$work/ast.out")
(cd "$work/tir" && dotnet exec MsilViaTirProject.dll > "$work/tir.out")
diff -u "$work/ast.out" "$work/tir.out"
printf '42\nst\n7\nloc\n2\n15\n2\nid-7!\n' | diff -u - "$work/tir.out"
if grep '^  fallback:' "$work/census.txt" | grep -v 'no TIR body'; then
  echo "::error::a project package has a TIR fallback other than the AST middle end's copies"
  exit 1
fi
# `examples/ui-customers` (restored `lyric-ui` generics over its own types, a generic whose signature names an interface of another package,
# D1379): nothing falls back from TIR but the AST middle end's copies, and each copy has a `Tir.Mono` instance of the same generic.
cd "$REPO_ROOT"
for dep in lyric-forms lyric-ui lyric-web lyric-ws; do
  "$lyric_bin" build --manifest "$dep/lyric.toml" --target dotnet >/dev/null
done
LYRIC_MSIL_VIA_TIR_VERBOSE=1 "$lyric_bin" build --manifest examples/ui-customers/lyric.toml --target dotnet --via-tir -o "$work/uc.dll" \
  2> "$work/uc_census.txt" >/dev/null
grep -q '^msil via-TIR: .* functions lowered from TIR' "$work/uc_census.txt" || {
  echo "::error::examples/ui-customers produced no TIR census"
  cat "$work/uc_census.txt"
  exit 1
}
if grep -E '^  fallback: ' "$work/uc_census.txt" | grep -v 'no TIR body'; then
  echo "::error::examples/ui-customers has a TIR fallback other than the AST middle end's copies"
  exit 1
fi
if grep 'uncovered copy' "$work/uc_census.txt"; then
  echo "::error::examples/ui-customers has an AST specialisation copy with no Tir.Mono instance"
  exit 1
fi
echo "msil via-TIR project e2e: ok"
