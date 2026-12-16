#!/usr/bin/env bash
# `lyric test` builds a project's packages in dependency order, so a call that leaves out a
# defaulted record field or parameter of another package takes the default that package's
# interface carries (D482, D1400, #10013).  A @test_module that declares a library package is merged
# into it and built with the whole library; the packages the merged one imports come first.
# Usage: test-package-order-e2e.sh [target...]   (default: dotnet jvm)
set -euo pipefail
lyric_bin="${LYRIC_BIN:-bin/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::lyric binary not found at $lyric_bin"
  exit 1
fi
targets=("$@")
if [ ${#targets[@]} -eq 0 ]; then targets=(dotnet jvm); fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/base" "$work/top" "$work/tests"
cat > "$work/lyric.toml" <<'TOML'
[package]
name = "orderlib"
version = "0.1.0"
[project]
name = "OrderLib"
output = "single"
output_assembly = "Lyric.OrderLib.dll"
[project.packages]
"OrderBase" = "base/base.l"
"OrderTop" = "top/top.l"
[project.tests]
"OrderTop" = "tests/top_tests.l"
TOML
cat > "$work/base/base.l" <<'LYR'
package OrderBase
import Std.Core
pub record Cfg {
  name: String
  tags: slice[String] = []
  limit: Option[Int] = None
  retries: Int = 3
}
pub func total(xs: in slice[String] = [], bonus: in Int = 4): Int { xs.length + bonus }
LYR
cat > "$work/top/top.l" <<'LYR'
package OrderTop
import OrderBase
pub func retriesOf(c: in Cfg): Int { c.retries }
LYR
cat > "$work/tests/top_tests.l" <<'LYR'
@test_module
package OrderTop
import Std.Core
import Std.Testing
import OrderBase
test "a call that leaves out another package's defaults takes them" {
  val c = Cfg(name = "a")
  assertTrue(c.tags.length == 0, "the [] field default")
  assertTrue(retriesOf(c) == 3, "the literal field default")
  assertTrue(total() == 4, "the [] parameter default")
}
LYR
run_tests() {
  local variant="$1" skipNative="${2:-}" t
  for t in "${targets[@]}"; do
    # A native test build is one whole-program compile, so a library `main` collides with the runner's (#10026).
    if [ "$skipNative" = "skip-native" ] && [ "$t" = "native" ]; then continue; fi
    echo "== lyric test --target $t (strict, $variant)"
    out="$(LYRIC_MSIL_TIR_STRICT=1 "$lyric_bin" test --manifest "$work/lyric.toml" --target "$t" 2>&1)" || {
      echo "$out"
      echo "::error::lyric test --target $t ($variant) failed (#10013)"
      exit 1
    }
    echo "$out" | tail -3
    if echo "$out" | grep -q "I0002"; then
      echo "::error::I0002 on --target $t ($variant) (#10013)"
      exit 1
    fi
    if ! echo "$out" | grep -q "1 passed, 0 failed"; then
      echo "::error::the test did not run and pass on --target $t ($variant)"
      exit 1
    fi
  done
}
run_tests "library packages first"
# A manifest that lists a package before the package it imports builds the same (#10025): the packages are checked in
# dependency order, and the results stay in the manifest's order.
cp "$work/lyric.toml" "$work/lyric.toml.listed"
misorder_manifest() {
  sed -i '/^"OrderBase" = "base\/base.l"$/d' "$work/lyric.toml"
  sed -i 's|^"OrderTop" = "top/top.l"$|"OrderTop" = "top/top.l"\n"OrderBase" = "base/base.l"|' "$work/lyric.toml"
  grep -n '^"Order' "$work/lyric.toml"
}
restore_manifest() { cp "$work/lyric.toml.listed" "$work/lyric.toml"; }
misorder_manifest
run_tests "the manifest lists a package before its dependency"
restore_manifest
# A library package that declares `main` must not take over the entry point (#2885): the entry's
# synthesised runner `main` stays first, and a call that leaves out another package's default still takes the default its
# interface carries, because each front end checks a package after the packages it imports (#10025).
cat >> "$work/base/base.l" <<'LYR'
pub func main(): Int { 7 }
LYR
cat > "$work/tests/top_tests.l" <<'LYR'
@test_module
package OrderTop
import Std.Core
import Std.Testing
import OrderBase
test "the entry's runner stays the entry point and the defaults are carried" {
  val c = Cfg(name = "a")
  assertTrue(retriesOf(c) == 3, "the literal field default")
  assertTrue(total() == 4, "the parameter default")
}
LYR
run_tests "a library package declares main" skip-native
misorder_manifest
run_tests "a library package declares main and the manifest lists a package before its dependency" skip-native
restore_manifest
# A doc comment that shows `func main()` is not a `main`: the library stays before the tests, so a protected
# type whose fields default to a call (`newMap()`) and a record with such a field, declared by a library
# package, are constructed in a separate test package with the defaults their interface carries (#10032).
work2="$(mktemp -d)"
trap 'rm -rf "$work" "$work2"' EXIT
mkdir -p "$work2/lib" "$work2/tests"
cat > "$work2/lyric.toml" <<'TOML'
[package]
name = "doclib"
version = "0.1.0"
[project]
name = "DocLib"
output = "single"
output_assembly = "Lyric.DocLib.dll"
[project.packages]
"DocLib.Host" = "lib/host.l"
[project.tests]
"DocLib.HostTests" = "tests/host_tests.l"
TOML
cat > "$work2/lib/host.l" <<'LYR'
//! A host is started from a program's entry point:
//!
//!   func main(): Unit {
//!     val reg = Registry()
//!   }
package DocLib.Host
import Std.Core
import Std.Collections
pub record Entry {
  id: String
  n: Int
}
pub protected type Registry {
  var byId: Map[String, Entry] = newMap()
  var limit: Int = 3
  entry add(e: in Entry): Int {
    byId.add(e.id, e)
    byId.count + limit
  }
}
func baseLimit(): Int { 5 }
// A qualified read of a non-literal `pub val` is not linkable (T0115, #6133): the entry is built with the library.
pub val defaultLimit: Int = baseLimit()
pub record Holder {
  name: String
  entries: Map[String, Entry] = newMap()
}
LYR
cat > "$work2/tests/host_tests.l" <<'LYR'
@test_module
package DocLib.HostTests
import Std.Core
import Std.Collections
import Std.Testing
import DocLib.Host
test "a protected type of another package takes its call-valued field defaults" {
  val reg = Host.Registry()
  assertTrue(reg.add(Host.Entry(id = "a", n = 1)) == 4, "the map and the literal default")
}
test "a qualified read of a non-literal pub val builds the entry with the library" {
  assertTrue(Host.defaultLimit == 5, "defaultLimit")
}
test "a record of another package takes its call-valued field default" {
  val h = Host.Holder(name = "x")
  assertTrue(h.entries.count == 0, "the newMap() default")
}
LYR
for t in "${targets[@]}"; do
  if [ "$t" = "native" ]; then continue; fi
  echo "== lyric test --target $t (strict, a doc comment names main)"
  out="$(LYRIC_MSIL_TIR_STRICT=1 "$lyric_bin" test --manifest "$work2/lyric.toml" --target "$t" 2>&1)" || {
    echo "$out"
    echo "::error::lyric test --target $t failed with a doc comment naming main (#10032)"
    exit 1
  }
  echo "$out" | tail -3
  if echo "$out" | grep -q "I0002" || ! echo "$out" | grep -q "1 passed, 0 failed"; then
    echo "::error::the protected-type default case did not pass on --target $t (#10032)"
    exit 1
  fi
done
echo "packages build in dependency order under lyric test"
