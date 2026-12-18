#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# msil-via-tir-restored-valuegeneric-e2e.sh - a strict package calls the methods of a restored value-generic record and union (D1492).
#
# `Vec[N: Nat]` and `Path[N: Nat]` are declared in a library built on its own; their methods are dot-named generic functions
# (D173), which the consumer specialises per length from the body the library's interface carries.  The application calls them at
# two lengths (2 and 3) with no fallback, and also a dot-named function over a type parameter (`Flag.pick[T]`): it builds in strict
# mode and prints what the program is specified to print.  A clause of a carried function (`requires: i >= 0`) holds in the specialisation: a
# negative index stops the program.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/msil-via-tir-restored-valuegeneric-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d "${TMPDIR:-/tmp}/msil-via-tir-restored-valuegeneric.XXXXXX")"
trap 'rm -rf "$work"' EXIT
cp -r scripts/ci/msil-via-tir-restored-valuegeneric "$work/p"
cd "$work/p"

# Strict: no fallback in either package.
rm -rf lib/bin app/lyric.lock
LYRIC_MSIL_VIA_TIR=1 "$lyric_bin" build --manifest lib/lyric.toml --target dotnet 2> "$work/lib.census.txt" >/dev/null || {
  cat "$work/lib.census.txt"
  echo "::error::the library does not build"
  exit 1
}
mkdir -p "$work/tir"
LYRIC_MSIL_VIA_TIR=1 "$lyric_bin" build --manifest app/lyric.toml --target dotnet -o "$work/tir/VgenApp.dll" \
  2> "$work/app.census.txt" >/dev/null || {
  cat "$work/app.census.txt"
  echo "::error::the application does not build"
  exit 1
}
cp lib/bin/VgenLib.dll "$work/tir/"
(cd "$work/tir" && dotnet exec VgenApp.dll > "$work/tir.out")
cat "$work/lib.census.txt" "$work/app.census.txt"
printf '9 2 18\n6 3 12\n3\n2 3\n3x\n' | diff -u - "$work/tir.out"
if grep -h '^  fallback:' "$work/lib.census.txt" "$work/app.census.txt"; then
  echo "::error::a package has a function the typed IR did not lower"
  exit 1
fi

# The clause of the carried `Vec.at` is asserted in its specialisation.
sed 's/v3.at(2)/v3.at(0 - 1)/' app/src/app.l > "$work/neg.l"
cp "$work/neg.l" app/src/app.l
rm -rf app/lyric.lock
LYRIC_MSIL_VIA_TIR=1 "$lyric_bin" build --manifest app/lyric.toml --target dotnet -o "$work/tir/VgenApp.dll" >/dev/null 2>&1 || {
  echo "::error::the negative-index application does not build"
  exit 1
}
if (cd "$work/tir" && dotnet exec VgenApp.dll > "$work/neg.out" 2> "$work/neg.err"); then
  echo "::error::a negative index passed the carried precondition"
  cat "$work/neg.out"
  exit 1
fi
if ! grep -q 'i >= 0' "$work/neg.err"; then
  echo "::error::the violated precondition is not named"
  cat "$work/neg.err"
  exit 1
fi
echo "msil via-TIR restored value-generic e2e: ok"
