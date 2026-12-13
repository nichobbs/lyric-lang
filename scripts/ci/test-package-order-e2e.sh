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
# A library package that declares `main` must not take over the entry point (#2885): the entry's
# synthesised runner `main` stays first, so the tests still run.  That shape keeps the entry's package
# first, so a call there that leaves out another package's default is still counted (#10025); this
# case leaves none out.
cat >> "$work/base/base.l" <<'LYR'
pub func main(): Int { 7 }
LYR
cat > "$work/tests/top_tests.l" <<'LYR'
@test_module
package OrderTop
import Std.Core
import Std.Testing
import OrderBase
test "the entry's runner stays the entry point" {
  assertTrue(retriesOf(Cfg(name = "a", tags = [], limit = None, retries = 3)) == 3, "retries")
}
LYR
run_tests "a library package declares main" skip-native
echo "packages build in dependency order under lyric test"
