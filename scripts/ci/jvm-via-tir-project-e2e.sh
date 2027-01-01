#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# jvm-via-tir-project-e2e.sh - a two-package project built with `--via-tir`
# on the JVM (docs/70 phase 4b, D990): the TIR of every package is built over
# one interner and monomorphised once, so a generic of one package called from
# another is lowered from TIR in the calling package, and a generic of the same name in each package keeps its own instance (D1153).  Requires the output
# the program is specified to print and no fallback in either project package.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/jvm-via-tir-project-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

# These scripts read the census a build prints on stderr, so a job that collects the census in files
# (LYRIC_JVM_TIR_CENSUS_FILE, D1122) does not apply to them; every build below names its own path with a flag.
unset LYRIC_JVM_TIR_CENSUS_FILE LYRIC_JVM_TIR_REPORT LYRIC_JVM_VIA_TIR_TRACE

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d "${TMPDIR:-/tmp}/jvm-via-tir-project.XXXXXX")"
trap 'rm -rf "$work"' EXIT
cp -r scripts/ci/jvm-via-tir-project "$work/p"
cd "$work/p"
cp app/app.l "$work/app.l.in"
sed -i 's/SINKARG/2/' app/app.l

"$lyric_bin" build --manifest lyric.toml --target jvm --via-tir -o "$work/tir.jar" 2> "$work/census.txt" >/dev/null
cat "$work/census.txt"
java -jar "$work/tir.jar" > "$work/tir.out"
printf '8\n7\n22\n7\n5\n15\n0\n4\n11\n3\n1\n2\n6\n7\nbig\n100\n' | diff -u - "$work/tir.out"
grep -q "^jvm via-TIR bundled XLib: " "$work/census.txt" || {
  echo "::error::XLib was not lowered from its own TIR"
  exit 1
}
if grep -E '^  fallback:|^  bundled fallback: XLib:' "$work/census.txt"; then
  echo "::error::a project package has a TIR fallback"
  exit 1
fi
# The `requires:` an `impl` in another package inherits from a method written without `self` is asserted (#9043, #8983).
cp "$work/app.l.in" app/app.l
sed -i 's/SINKARG/0/' app/app.l
"$lyric_bin" build --manifest lyric.toml --target jvm --via-tir -o "$work/sink.jar" > /dev/null 2>&1
if java -jar "$work/sink.jar" > "$work/sink.out" 2> "$work/sink.err" || ! grep -q 'requires n > 0\|requires v > 0' "$work/sink.err"; then
  echo "::error::the inherited requires: of Sink.put was not asserted by the impl in another package"
  cat "$work/sink.err"
  exit 1
fi
# The same clause from the interface of a restored dependency (built on its own, consumed through [dependencies]).
cd "$REPO_ROOT"
rm -rf "$work/r"
cp -r scripts/ci/tir-impl-inherits-restored "$work/r"
(cd "$work/r/lib" && "$lyric_bin" build --target jvm > /dev/null 2>&1) || {
  echo "::error::the restored interface library failed to build"
  exit 1
}
(cd "$work/r/app" && "$lyric_bin" build --target jvm -o "$work/rapp.jar" > /dev/null 2>&1) || {
  echo "::error::an impl of a restored interface failed to build"
  exit 1
}
if java -jar "$work/rapp.jar" > "$work/rapp.out" 2> "$work/rapp.err" || [ "$(head -1 "$work/rapp.out")" != 6 ] ||
  ! grep -qF 'requires positive(v)' "$work/rapp.err"; then
  echo "::error::the inherited requires: of a restored interface was not asserted by the impl"
  cat "$work/rapp.out" "$work/rapp.err"
  exit 1
fi
# A restored dependency's generics over `slice[T]` instantiated at `Byte` and at every other scalar in the consumer: a slice of a scalar is its
# primitive array and the carried bodies are erased where they read a `slice[T]` (D1521, D1524, #9245, #10187).  The dependency is built on its own and consumed through `[dependencies]`.
rm -rf "$work/sb"
cp -r scripts/ci/jvm-via-tir/slicebyte-restored "$work/sb"
(cd "$work/sb/lib" && "$lyric_bin" build --target jvm > /dev/null 2>&1) || {
  echo "::error::the slice[T] restored library failed to build"
  exit 1
}
(cd "$work/sb/app" && "$lyric_bin" build --target jvm -o "$work/sbapp.jar" > /dev/null 2>&1) || {
  echo "::error::a consumer of a restored generic over slice[T] at a scalar failed to build"
  exit 1
}
java -jar "$work/sbapp.jar" > "$work/sbapp.out" 2> "$work/sbapp.err" || {
  echo "::error::a restored generic over slice[T] at a scalar failed at run time"
  cat "$work/sbapp.err"
  exit 1
}
printf '3\n200\n1\n5\n3\n200\n2\n5\n4\n7\n6\n9000000000\n2\n1.5\n3.5\n2.25\n1.5\ntrue\ntrue\na\nz\n4000000000\n18446744073709551615\n' | diff -u - "$work/sbapp.out"
echo "restored generics over slice[T] at every scalar element type: ok"
cd "$work/p"
# A call of another package's generic function links the specialisation the AST lowering emitted in the calling package (D1210).
if grep -q 'does not know' "$work/census.txt"; then
  echo "::error::a call of a generic function of another package found no callee"
  grep 'does not know' "$work/census.txt"
  exit 1
fi
# `examples/ui-customers` (the compiler's largest project fixture of generics across packages): every function of its own and of the
# `lyric-ui` packages is lowered from TIR. The AST copies are named by the whole package path of each type argument (D1280), a copy of a
# generic of another package may carry the `__in__<Package>` alias, and a specialisation of a generic body does not take another's
# expected types (`dialogButton` in `dialogView` at two message types). The 110 includes the two copies of the generic
# `Ui.Core.fire`, each split by its `requires:` into a caller-side check and a body (D1600).
cd "$REPO_ROOT"
"$lyric_bin" build --manifest examples/ui-customers/lyric.toml --target jvm --via-tir -o "$work/uc.jar" 2> "$work/uc_census.txt" >/dev/null
if grep -E '^  (bundled )?fallback: (Customers|Ui|Forms)' "$work/uc_census.txt"; then
  echo "::error::examples/ui-customers has a TIR fallback in its own or the lyric-ui packages"
  exit 1
fi
grep -q '^jvm via-TIR bundled Customers.App: 110 of 110' "$work/uc_census.txt" || {
  echo "::error::Customers.App was not lowered entirely from TIR"
  grep 'Customers.App' "$work/uc_census.txt"
  exit 1
}
cd "$REPO_ROOT"
LYRIC_BIN="$lyric_bin" bash scripts/ci/jvm-impl-inherits-e2e.sh
# Members of restored records called on their concrete types: a member-less `impl` of a third library's interface
# (the default method, #8667) and an `impl` of a host interface returning `byte[]` (D1703).
rm -rf "$work/ri"
cp -r "$REPO_ROOT/scripts/ci/jvm-restored-impl" "$work/ri"
for d in a b; do
  (cd "$work/ri/$d" && "$lyric_bin" build --target jvm > "$work/ri-$d.log" 2>&1) || {
    echo "::error::the restored library $d failed to build"
    cat "$work/ri-$d.log"
    exit 1
  }
done
(cd "$work/ri/app" && "$lyric_bin" build --target jvm -o "$work/riapp.jar" > "$work/ri-app.log" 2>&1) || {
  echo "::error::the consumer of the restored impls failed to build"
  cat "$work/ri-app.log"
  exit 1
}
java -jar "$work/riapp.jar" > "$work/ri.out"
printf '42\nnone\n3\n' | diff -u - "$work/ri.out"
echo "jvm via-TIR project e2e: ok"
