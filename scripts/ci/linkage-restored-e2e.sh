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
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/linkage-restored-e2e.sh [native]
#
# `native` runs the --target native leg alone (docs/76 N-P1): the library is built to an archive, its sources
# are deleted, the application is built from the interface and the archive, and each way the prebuilt library
# can be wrong is refused.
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

if [ "${1:-}" = "native" ]; then
  echo "=== --target native"
  cp -r scripts/ci/linkage-restored "$work/nat"
  rm -f "$work/nat/app/lyric.lock"
  app="$work/nat/app/lyric.toml"
  LYRIC_NATIVE_PREBUILT=objects "$lyric_bin" build --manifest "$app" --target native -o "$work/nat/src.bin" >/dev/null
  "$work/nat/src.bin" > "$work/nat.src.out"
  printf '%s\n' "$expected" | diff -u - "$work/nat.src.out"
  cp -r "$work/nat/src.bin.prebuilt" "$work/nat/prebuilt"
  "$lyric_bin" interface dump "$work/nat/prebuilt/LinkLib.lyri" > "$work/nat.dump"
  check_table native "$work/nat.dump"
  mv "$work/nat/lib/src" "$work/nat/src.deleted"
  consume() { # output-name, prebuilt directory
    LYRIC_NATIVE_PREBUILT_DIR="$2" "$lyric_bin" build --manifest "$app" --target native -o "$work/nat/$1" > "$work/nat/$1.log" 2>&1
  }
  consume linked.bin "$work/nat/prebuilt" || { cat "$work/nat/linked.bin.log"; echo "::error::the native build from the interface failed"; exit 1; }
  "$work/nat/linked.bin" > "$work/nat.out"
  printf '%s\n' "$expected" | diff -u - "$work/nat.out"

  refused() { # name, pattern, prebuilt directory
    if consume "$1.bin" "$3"; then
      cat "$work/nat/$1.bin.log"; echo "::error::'$1' was accepted"; exit 1
    fi
    grep -q "$2" "$work/nat/$1.bin.log" || { cat "$work/nat/$1.bin.log"; echo "::error::'$1' does not report $2"; exit 1; }
  }
  broken() { # name: a fresh copy of the prebuilt directory
    rm -rf "$work/nat/$1"
    cp -r "$work/nat/prebuilt" "$work/nat/$1"
    echo "$work/nat/$1"
  }
  dir="$(broken rt-abi)"; sed -i 's/^rt_abi = .*/rt_abi = 99/' "$dir/LinkLib.native.toml"
  refused rt-abi "B0067.*runtime ABI" "$dir"
  dir="$(broken native-abi)"; sed -i 's/^native_abi = .*/native_abi = 99/' "$dir/LinkLib.native.toml"
  refused native-abi "B0067.*code generator ABI" "$dir"
  dir="$(broken no-archive)"; rm "$dir/libLinkLib.a"
  refused no-archive "B0069.*no archive" "$dir"
  dir="$(broken no-record)"; rm "$dir/LinkLib.native.toml"
  refused no-record "B0069.*no build record" "$dir"
  dir="$(broken other-archive)"; printf 'x' >> "$dir/libLinkLib.a"
  refused other-archive "B0069.*not the archive" "$dir"
  dir="$(broken other-record)"; sed -i 's/^interface_sha256 = .*/interface_sha256 = "0"/' "$dir/LinkLib.native.toml"
  refused other-record "B0069.*not the interface" "$dir"
  dir="$(broken tampered)"; tamper_interface "$dir/LinkLib.lyri"
  refused tampered "B0069.*not the interface" "$dir"
  echo "linkage restored e2e (native): ok"
  exit 0
fi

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
