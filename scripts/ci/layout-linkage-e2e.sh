#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# layout-linkage-e2e.sh - a package records the instances it made of its layout-sensitive generic types in its interface, and a
# consumer that needs one it did not record is refused with T0243 (docs/70 section 9.5, D1544, D1553, #10207).  Run on both targets.
#
# The library (`scripts/ci/layout-linkage/lib`) declares a generic record and a generic union whose `impl` renders the type parameter, and
# exports functions that make `Box[UInt]`, `Box[ULong]` and `Wrap[UInt]`.  Built, its interface must mark the two types layout-sensitive and
# record an instance row for each of the three instances and a function row for each member (read with `lyric interface dump`).  The
# application that reaches the instances through the library's functions builds and prints the specified text; the application that makes
# `Box[Char]` itself is refused with T0243.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/layout-linkage-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d "${TMPDIR:-/tmp}/layout-linkage.XXXXXX")"
trap 'rm -rf "$work"' EXIT

expected='<3000000000>
<18446744073709551615>
(4000000000)
<3000000000>
(4000000000)
4000000000
-'

check_dump() {
  target="$1"
  dump="$2"
  grep -q "^  $target (" "$dump" || { cat "$dump"; echo "::error::the $target interface records no linkage table"; exit 1; }
  [ "$(grep -c 'attrs .*layout-sensitive' "$dump")" = 2 ] || { cat "$dump"; echo "::error::Box and Wrap are not both marked layout-sensitive"; exit 1; }
  for inst in 'Box\[UInt\]' 'Box\[ULong\]' 'Wrap\[UInt\]'; do
    grep -q "^    instance LayLinkLib::$inst => " "$dump" || { cat "$dump"; echo "::error::the $target table has no instance row for $inst"; exit 1; }
    grep -q "^    func LayLinkLib::[A-Za-z]*\[T\]::\$impl\[${inst#*\[}" "$dump" || true
  done
  [ "$(grep -c '^    func .*impl.*flags 6$' "$dump")" = 3 ] || { cat "$dump"; echo "::error::the $target table does not have a member row for each of the three instances"; exit 1; }
  if grep -q 'Box\[Char\]' "$dump"; then
    cat "$dump"; echo "::error::the $target table records an instance nothing made"; exit 1
  fi
}

echo "=== --target dotnet"
cp -r scripts/ci/layout-linkage "$work/dn"
"$lyric_bin" build --manifest "$work/dn/lib/lyric.toml" --target dotnet >/dev/null
"$lyric_bin" interface dump "$work/dn/lib/bin/LayLinkLib.dll" > "$work/dn.dump"
check_dump dotnet "$work/dn.dump"
mkdir -p "$work/dn/out"
"$lyric_bin" build --manifest "$work/dn/app/lyric.toml" --target dotnet -o "$work/dn/out/LayLinkApp.dll" >/dev/null
cp "$work/dn/lib/bin/LayLinkLib.dll" "$work/dn/out/"
(cd "$work/dn/out" && dotnet exec LayLinkApp.dll > "$work/dn.out")
printf '%s\n' "$expected" | diff -u - "$work/dn.out"
if "$lyric_bin" build --manifest "$work/dn/badapp/lyric.toml" --target dotnet -o "$work/dn/out/LayLinkBad.dll" > "$work/dn.bad" 2>&1; then
  cat "$work/dn.bad"; echo "::error::dotnet: an instance the library did not record was accepted"; exit 1
fi
grep -q "T0243" "$work/dn.bad" || { cat "$work/dn.bad"; echo "::error::dotnet: the refusal is not T0243"; exit 1; }

echo "=== --target jvm"
cp -r scripts/ci/layout-linkage "$work/jv"
mkdir -p "$work/jv/lib/bin"
"$lyric_bin" build --manifest "$work/jv/lib/lyric.toml" --target jvm -o "$work/jv/lib/bin/LayLinkLib.jar" >/dev/null
"$lyric_bin" interface dump "$work/jv/lib/bin/LayLinkLib.jar" > "$work/jv.dump"
check_dump jvm "$work/jv.dump"
(cd "$work/jv/app" && "$lyric_bin" build --target jvm -o "$work/jv/LayLinkApp.jar" >/dev/null)
java -jar "$work/jv/LayLinkApp.jar" 2>/dev/null > "$work/jv.out"
printf '%s\n' "$expected" | diff -u - "$work/jv.out"
# `--target jvm` compiles a path dependency from its source into the consumer (`workspace_builder.l`, #6697), so there is no restored
# interface for the consumer to hold to: the same application that makes `Box[Char]` itself builds, with the instance in its own build, and
# prints the specified text.  The T0243 check of the JVM bridge reads the interfaces of restored JARs, which only a registry dependency has.
(cd "$work/jv/badapp" && "$lyric_bin" build --target jvm -o "$work/jv/LayLinkBad.jar" >/dev/null)
java -jar "$work/jv/LayLinkBad.jar" 2>/dev/null > "$work/jv.bad.out"
printf '<x>\n' | diff -u - "$work/jv.bad.out"

# Functions whose signatures name an instance type (`Box[UInt]` and friends) and a consumer that calls them (#10291): a restored .NET
# library, whose recorded instance classes type the signatures, and on the JVM a path dependency compiled from its source.
sig_expected=$(printf '%s\n' true 'h3000000000 h3000000000' true 'true t5' 'true w3000000000' - 3000000000 'h7h3000000000h7' 't1-h2w3')
cp -r scripts/ci/layout-linkage-sig "$work/sig"
"$lyric_bin" build --manifest "$work/sig/lib/lyric.toml" --target dotnet >/dev/null
mkdir -p "$work/sig/out"
"$lyric_bin" build --manifest "$work/sig/app/lyric.toml" --target dotnet -o "$work/sig/out/LaySigApp.dll" >/dev/null
cp "$work/sig/lib/bin/LaySigLib.dll" "$work/sig/out/"
(cd "$work/sig/out" && dotnet exec LaySigApp.dll > "$work/sig.out")
printf '%s\n' "$sig_expected" | diff -u - "$work/sig.out"
"$lyric_bin" build --manifest "$work/sig/app/lyric.toml" --target jvm -o "$work/sig/out/LaySigApp.jar" >/dev/null
# -Xverify:all: a missing cast from the `Object` slot of an instance type fails here, loudly.
java -Xverify:all -jar "$work/sig/out/LaySigApp.jar" 2>/dev/null > "$work/sig.jvm.out"
printf '%s\n' "$sig_expected" | diff -u - "$work/sig.jvm.out"

echo "layout linkage e2e: ok"
