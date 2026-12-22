#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# linkage-restored-e2e.sh - a package binds the functions of a restored library by the linkage table of its interface
# (docs/70 section 9.5, D1552).  Run on both targets.
#
# The library (`scripts/ci/linkage-restored/lib`) exports a function with no parameters, a plain one, two
# functions of one arity, one taking a collection, and a generic whose carried body calls a private helper (a hidden export).  Built, its
# interface must record a table for the target with an entry per exported and hidden function (read with `lyric interface
# dump`); the application then builds against the restored library, calls each through the table and prints what the
# program is specified to print.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/linkage-restored-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d "${TMPDIR:-/tmp}/linkage-restored.XXXXXX")"
trap 'rm -rf "$work"' EXIT

expected='42
42
int 7
str x
13
26
abc
12
15
hi bo!
hi bo?
2
note done
a.
a2'

# Change one byte of the interface embedded in the built library at $1 (a DLL resource),
# so that its self-hash no longer matches (D1558).
tamper_interface() {
  python3 -I - "$1" <<'PY'
import sys
path = sys.argv[1]

def flip(data):
    start = data.find(b"LYRI")
    assert start >= 0, "no interface in " + path
    out = bytearray(data)
    out[start + 12] ^= 0x20
    return bytes(out)

data = open(path, "rb").read()
open(path, "wb").write(flip(data))
PY
}

check_table() {
  target="$1"
  dump="$2"
  grep -q "^  $target (" "$dump" || { cat "$dump"; echo "::error::the $target interface records no linkage table"; exit 1; }
  for fn in 'answer()' 'twice(Int)' 'showInt(Int)' 'showStr(String)' 'scale(Int)' 'bump(Box)' 'note(String)' 'pad(String)' 'pad(String,Int)'; do
    grep -q "func LinkLib::$fn => " "$dump" || { cat "$dump"; echo "::error::the $target table has no entry for $fn"; exit 1; }
  done
  if grep -q "func LinkLib::scale(Int) => .* flags 1\$" "$dump"; then :; else
    cat "$dump"; echo "::error::the $target entry of the hidden export scale is not marked hidden"; exit 1
  fi
}

echo "=== --target dotnet"
cp -r scripts/ci/linkage-restored "$work/dn"
rm -rf "$work/dn/lib/bin" "$work/dn/app/lyric.lock"
"$lyric_bin" build --manifest "$work/dn/lib/lyric.toml" --target dotnet >/dev/null
"$lyric_bin" interface dump "$work/dn/lib/bin/LinkLib.dll" > "$work/dn.dump"
check_table dotnet "$work/dn.dump"
mkdir -p "$work/dn/out"
"$lyric_bin" build --manifest "$work/dn/app/lyric.toml" --target dotnet -o "$work/dn/out/LinkApp.dll" >/dev/null
cp "$work/dn/lib/bin/LinkLib.dll" "$work/dn/out/"
(cd "$work/dn/out" && dotnet exec LinkApp.dll > "$work/dn.out")
printf '%s\n' "$expected" | diff -u - "$work/dn.out"
tamper_interface "$work/dn/lib/bin/LinkLib.dll"
if "$lyric_bin" build --manifest "$work/dn/app/lyric.toml" --target dotnet -o "$work/dn/out/Tampered.dll" > "$work/dn.tampered" 2>&1; then
  cat "$work/dn.tampered"; echo "::error::an edited interface was accepted on --target dotnet"; exit 1
fi
grep -q "I0013" "$work/dn.tampered" || { cat "$work/dn.tampered"; echo "::error::the dotnet failure does not report I0013"; exit 1; }

# A JVM path dependency is compiled into the application from source (#6771), so this half checks the producer's table and the
# program's output, not a consumer reading a prebuilt JAR's interface (restored_default_args_self_test.l and
# restored_packages_self_test.l cover that).
echo "=== --target jvm"
cp -r scripts/ci/linkage-restored "$work/jv"
rm -rf "$work/jv/lib/bin" "$work/jv/app/lyric.lock"
mkdir -p "$work/jv/lib/bin"
"$lyric_bin" build --manifest "$work/jv/lib/lyric.toml" --target jvm -o "$work/jv/lib/bin/LinkLib.jar" >/dev/null
"$lyric_bin" interface dump "$work/jv/lib/bin/LinkLib.jar" > "$work/jv.dump"
check_table jvm "$work/jv.dump"
(cd "$work/jv/app" && "$lyric_bin" build --target jvm -o "$work/jv/LinkApp.jar" >/dev/null)
java -jar "$work/jv/LinkApp.jar" 2>/dev/null > "$work/jv.out"
printf '%s\n' "$expected" | diff -u - "$work/jv.out"

echo "linkage restored e2e: ok"
