#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# private-helper-carry-e2e.sh — a `pub` generic of a built library calls the
# private helpers of its own package from another package (#8427, D215, D273).
# Run on both targets.
#
# A generic function's body is compiled into each package that calls it, where
# a private function of the declaring package cannot be bound.  The helpers a
# `pub` generic reaches travel with it under package-unique names:
#   - private generic helpers (D215), directly and through another helper;
#   - self-contained private non-generic helpers (D273).
# A private non-generic helper that reads module-level state is not copied (a
# copy would hold its own instance of the state) and stays T0123, which the
# negative leg pins (on the JVM; dotnet calls it through its host class, D1208).
#
# Usage: BUILD_CONFIG=Release scripts/ci/private-helper-carry-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
lyric_bin="$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG:-Debug}/lyric"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin"
  exit 1
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

write_lib() {
  dir="$1"
  mkdir -p "$dir/src"
  cat > "$dir/lyric.toml" <<'EOF'
[package]
name = "Carry.Lib"
version = "0.1.0"

[project]
name = "Carry.Lib"
output = "single"
output_assembly = "CarryLib.dll"

[project.packages]
"CarryLib" = "src/lib.l"
EOF
}

write_app() {
  dir="$1"
  mkdir -p "$dir/src" "$dir/tests"
  cat > "$dir/lyric.toml" <<'EOF'
[package]
name = "Carry.App"
version = "0.1.0"

[project]
name = "Carry.App"
output = "single"
output_assembly = "CarryApp.dll"

[project.packages]
"CarryApp" = "src/app.l"

[project.tests]
"CarryApp.Tests" = "tests/app_tests.l"

[dependencies]
"Carry.Lib" = { path = "../lib" }
EOF
}

# --- positive: private generic and self-contained non-generic helpers ---
mkdir -p "$work/ok"
write_lib "$work/ok/lib"
cat > "$work/ok/lib/src/lib.l" <<'EOF'
package CarryLib

func scale(n: Int): Int { n * 10 }
func bump(n: Int): Int { scale(n) + 1 }
func inner[S](x: S, f: (S) -> Int): Int { f(x) + bump(1) }

pub func outer[S](x: S, f: (S) -> Int): Int { inner(x, f) + 1 }
pub func outer2[S](x: S, f: (S) -> Int): Int { scale(f(x)) }
pub func viaLambda[S](x: S, f: (S) -> Int): Int {
  val body: (Int) -> Int = { n: Int -> bump(n) }
  body(f(x))
}
pub func applyIt[S](scale: (S) -> S, x: S): S { scale(x) }
EOF
write_app "$work/ok/app"
cat > "$work/ok/app/src/app.l" <<'EOF'
package CarryApp

import CarryLib

pub func run(): Int {
  outer(5, { v: Int -> v * 2 })
}
EOF
cat > "$work/ok/app/tests/app_tests.l" <<'EOF'
@test_module
package CarryApp.Tests

import Std.Testing
import CarryApp
import CarryLib

test "a pub generic reaches a private generic, which reaches a private helper" {
  assertEqualInt(CarryApp.run(), 22, "inner(5) + 1 = 10 + 11 + 1")
}

test "a pub generic reaches a private non-generic helper" {
  assertEqualInt(CarryLib.outer2(3, { v: Int -> v + 1 }), 40, "scale(4)")
}

test "a helper reached from a lambda of a pub generic" {
  assertEqualInt(CarryLib.viaLambda(7, { v: Int -> v + 1 }), 81, "bump(8)")
}

test "a parameter named like a helper is not a call to it" {
  assertEqualInt(CarryLib.applyIt({ n: Int -> n + 1 }, 4), 5, "the parameter was called")
}
EOF
"$lyric_bin" build --manifest "$work/ok/lib/lyric.toml"
for target in dotnet jvm; do
  echo "=== --target $target"
  "$lyric_bin" test --target "$target" --manifest "$work/ok/app/lyric.toml"
done

# --- positive: a carried generic keeps the invariant checks of its boundary (D1238) and reaches a private helper (D1208) ---
mkdir -p "$work/inv"
write_lib "$work/inv/lib"
cat > "$work/inv/lib/src/lib.l" <<'EOF2'
package CarryLib

pub record Wallet {
  balance: Int
  invariant: balance >= 0
}

pub func newWallet(b: in Int): Wallet {
  Wallet(balance = b)
}

pub func balanceOf(w: in Wallet): Int {
  w.balance
}

func take(w: in Wallet, n: in Int): Wallet {
  w.copy(balance = w.balance - n)
}

pub func spend[T](w: in Wallet, n: in Int, tag: in T): Wallet {
  take(w, n)
}
EOF2
write_app "$work/inv/app"
cat > "$work/inv/app/src/app.l" <<'EOF2'
package CarryApp

import CarryLib

pub func run(): Int {
  CarryLib.balanceOf(CarryLib.spend(CarryLib.newWallet(10), 4, "x"))
}
EOF2
cat > "$work/inv/app/tests/app_tests.l" <<'EOF2'
@test_module
package CarryApp.Tests

import Std.Testing
import CarryApp
import CarryLib

test "a carried generic returns a wallet within its invariant" {
  assertEqualInt(CarryApp.run(), 6, "10 - 4")
}

test "a carried generic checks the invariant of its result" {
  val w = CarryLib.newWallet(10)
  assertPanicsWith("overdraft", "invariant", { -> val _ = CarryLib.spend(w, 99, "x"); () })
}
EOF2
"$lyric_bin" build --manifest "$work/inv/lib/lyric.toml"
for target in dotnet jvm; do
  echo "=== --target $target (invariant boundary)"
  "$lyric_bin" test --target "$target" --manifest "$work/inv/app/lyric.toml"
done

# --- positive: a carried generic over a generic invariant type keeps the boundary checks (D1239) ---
mkdir -p "$work/ginv"
write_lib "$work/ginv/lib"
cat > "$work/ginv/lib/src/lib.l" <<'EOF2'
package CarryLib

pub record Tank[T] {
  label: T
  level: Int
  invariant: level >= 0
}

pub func newTank[T](label: in T, level: in Int): Tank[T] {
  Tank(label = label, level = level)
}

pub func levelOf[T](t: in Tank[T]): Int {
  t.level
}

func drain[T](t: in Tank[T], n: in Int): Tank[T] {
  t.copy(level = t.level - n)
}

pub func consume[T](t: in Tank[T], n: in Int): Tank[T] {
  drain(t, n)
}
EOF2
write_app "$work/ginv/app"
cat > "$work/ginv/app/src/app.l" <<'EOF2'
package CarryApp

import CarryLib

pub func run(): Int {
  CarryLib.levelOf(CarryLib.consume(CarryLib.newTank("t", 10), 4))
}
EOF2
cat > "$work/ginv/app/tests/app_tests.l" <<'EOF2'
@test_module
package CarryApp.Tests

import Std.Testing
import CarryApp
import CarryLib

test "a carried generic over a generic invariant type returns a tank within its invariant" {
  assertEqualInt(CarryApp.run(), 6, "10 - 4")
}

test "a carried generic over a generic invariant type checks the invariant of its result" {
  val t = CarryLib.newTank("t", 10)
  assertPanicsWith("overdrawn", "invariant", { -> val _ = CarryLib.consume(t, 99); () })
}
EOF2
"$lyric_bin" build --manifest "$work/ginv/lib/lyric.toml"
for target in dotnet jvm; do
  echo "=== --target $target (generic invariant boundary)"
  "$lyric_bin" test --target "$target" --manifest "$work/ginv/app/lyric.toml"
done

# --- negative: a generic the interface cannot describe is I0008 with the reason (D1548, #10299); dotnet only, a JVM
# path dependency is compiled from source ---
mkdir -p "$work/held"
write_lib "$work/held/lib"
cat > "$work/held/lib/src/lib.l" <<'EOF2'
package CarryLib

pub record Box {
  n: Int
  invariant: match n {
    case 0 -> false
    case _ -> true
  }
}

pub func makeBox(n: in Int): Box {
  Box(n = n)
}

pub protected type Cell[T] {
  var n: Int = 1
  invariant: n > 0

  entry count(): Int {
    n
  }
}

pub func unbox[S](b: in Box, x: in S): S {
  x
}

pub func peek[T](c: in Cell[T], x: in T): T {
  x
}

pub func checked[S](n: in Int, x: in S): S
  requires: match n {
    case 0 -> false
    case _ -> true
  }
{
  x
}
EOF2
write_app "$work/held/app"
cat > "$work/held/app/src/app.l" <<'EOF2'
package CarryApp

import CarryLib

pub func viaInvariant(): String {
  CarryLib.unbox(CarryLib.makeBox(1), "a")
}

pub func viaGenericProtected(): String {
  val c: Cell[String] = Cell()
  CarryLib.peek(c, "b")
}

pub func viaContract(): String {
  CarryLib.checked(1, "c")
}
EOF2
rm -rf "$work/held/app/tests"
sed -i '/^\[project.tests\]/,/^$/d' "$work/held/app/lyric.toml"
"$lyric_bin" build --manifest "$work/held/lib/lyric.toml"
echo "=== --target dotnet (held-back generics)"
if "$lyric_bin" build --manifest "$work/held/app/lyric.toml" --target dotnet > "$work/held/out.log" 2>&1; then
  echo "::error::a generic the interface cannot describe built"
  cat "$work/held/out.log"
  exit 1
fi
for want in "viaInvariant calls CarryLib::unbox" "viaGenericProtected calls CarryLib::peek" "viaContract calls CarryLib::checked"; do
  if ! grep -q "I0008.*$want" "$work/held/out.log"; then
    echo "::error::expected an I0008 naming '$want'"
    cat "$work/held/out.log"
    exit 1
  fi
done
if grep -q "I0004" "$work/held/out.log"; then
  echo "::error::a held-back generic was reported as I0004"
  cat "$work/held/out.log"
  exit 1
fi

# --- negative: a helper that reads module state is not copied ---
mkdir -p "$work/state"
write_lib "$work/state/lib"
cat > "$work/state/lib/src/lib.l" <<'EOF'
package CarryLib

val counter: Int = 41
func readsState(n: Int): Int { n + counter }

pub func outer[S](x: S, f: (S) -> Int): Int { readsState(f(x)) }
EOF
write_app "$work/state/app"
cat > "$work/state/app/src/app.l" <<'EOF'
package CarryApp

import CarryLib

pub func run(): Int {
  outer(1, { v: Int -> v })
}
EOF
cat > "$work/state/app/tests/app_tests.l" <<'EOF'
@test_module
package CarryApp.Tests

import Std.Testing
import CarryApp

test "a helper that reads module state" {
  assertEqualInt(CarryApp.run(), 42, "state")
}
EOF
"$lyric_bin" build --manifest "$work/state/lib/lyric.toml"
# dotnet emits every private function public in its host class (D1205), so the carried body calls `readsState` there and shares its
# module state (D1208): the build succeeds and the test passes.  The JVM does too since its typed IR body of the carried instance is taken before the AST copy, which
# is where T0123 was raised (D1395).
echo "=== --target dotnet (state helper called through its host class)"
"$lyric_bin" test --target dotnet --manifest "$work/state/app/lyric.toml" 2>&1 | tee "$work/state.out" || true
if ! grep -q "^# fail  0" "$work/state.out" || ! grep -q "^# pass  1" "$work/state.out"; then
  echo "::error::a helper that reads module state was not called through its host class on --target dotnet"
  exit 1
fi
echo "=== --target jvm (state helper called through its host class)"
"$lyric_bin" test --target jvm --manifest "$work/state/app/lyric.toml" 2>&1 | tee "$work/state.jvm.out" || true
if ! grep -q "^# fail  0" "$work/state.jvm.out" || ! grep -q "^# pass  1" "$work/state.jvm.out"; then
  echo "::error::a helper that reads module state was not called through its host class on --target jvm"
  exit 1
fi
echo "private helpers of a pub generic cross the package boundary on both targets"

# The linkage table of a restored library (D1552) is read by the same carried-helper calls, so its e2e runs here: the CI step
# above is where a library built by the compiler under test and its consumer are both on hand on both targets.
# A held-back free generic is I0008 while a held-back member keeps its working fallback (D1548).
LYRIC_BIN="$lyric_bin" bash "$REPO_ROOT/scripts/ci/heldback-generic-e2e.sh"
# Contracts, invariants and `pub` defaults that use `match`, blocks and lambdas are carried to the consumer (D1561).
LYRIC_BIN="$lyric_bin" bash "$REPO_ROOT/scripts/ci/carriable-interface-e2e.sh"
LYRIC_BIN="$lyric_bin" bash "$REPO_ROOT/scripts/ci/linkage-restored-e2e.sh"

# The instances a package made of its layout-sensitive generic types are recorded in its interface, and a consumer that needs one the
# package did not record is refused with T0243 (D1553): the same library-and-consumer pair on both targets, so it runs here too.
LYRIC_BIN="$lyric_bin" bash "$REPO_ROOT/scripts/ci/layout-linkage-e2e.sh"
