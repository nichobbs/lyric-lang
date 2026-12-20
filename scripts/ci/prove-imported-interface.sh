#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# prove-imported-interface.sh: `lyric prove` applies the contracts of a
# built dependency read from its package interface (docs/70 §10.3, D1181,
# D1182, D1183).  Through the real CLI, against a library built to an
# assembly and a project that depends on it by path:
#   - a precondition the caller discharges, and a postcondition the library
#     proves (the caller's own `ensures:` follows from it), is proved;
#   - a call that breaks the library's `requires:` is a counterexample;
#   - a `@proof_required` caller does not assume the postcondition of a
#     library function that was not proven (the owner-ruled conservative
#     policy), so a proof that needs it fails;
#   - a `@proof_required` caller may not call a `@runtime_checked`
#     library's function (V0002), but may call its `@axiom` function.
#
#   BUILD_CONFIG=Release bash scripts/ci/prove-imported-interface.sh
# ---------------------------------------------------------------------------
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG:-Debug}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::lyric binary not found at $lyric_bin"
  exit 1
fi
work="$(mktemp -d)"
out="$work/out"
err="$work/err"
# KEEP_WORK=1 leaves the temporary work directory in place, to debug a failing case.
[ -n "${KEEP_WORK:-}" ] || trap 'rm -rf "$work"' EXIT

fail() {
  echo "FAIL: $1"
  echo "--- stdout"; cat "$out"
  echo "--- stderr"; cat "$err"
  exit 1
}

run() {
  local rc=0
  "$@" > "$out" 2> "$err" || rc=$?
  echo "$rc"
}

# One library of each level, each built to an assembly.
make_lib() {
  local dir="$1" name="$2" header="$3"
  mkdir -p "$work/$dir/src"
  cat > "$work/$dir/lyric.toml" <<TOML
[package]
name = "$name"
version = "0.1.0"

[project]
name = "$name"
output = "single"
output_assembly = "$name.dll"

[project.packages]
"$name" = "src/lib.l"
TOML
  cat > "$work/$dir/src/lib.l" <<L
$header
package $name

pub func sub(a: Int, b: Int): Int
  requires: a >= b
  ensures: result >= 0
  ensures: result == a - b
{
  a - b
}

@axiom
pub func trusted(a: Int): Int
  ensures: result == a
L
  "$lyric_bin" build --manifest "$work/$dir/lyric.toml" > "$out" 2> "$err" || fail "building $name"
}

make_app() {
  local dir="$1" name="$2" lib="$3" libdir="$4" body="$5" header="$6"
  mkdir -p "$work/$dir/src"
  cat > "$work/$dir/lyric.toml" <<TOML
[package]
name = "$name"
version = "0.1.0"

[project]
name = "$name"
output = "single"
output_assembly = "$name.dll"

[project.packages]
"$name" = "src/app.l"

[dependencies]
"$lib" = { path = "../$libdir" }
TOML
  cat > "$work/$dir/src/app.l" <<L
$header
package $name

import $lib

$body
L
  "$lyric_bin" restore --manifest "$work/$dir/lyric.toml" > "$out" 2> "$err" || fail "restoring $name's dependencies"
}

make_lib provlib ProvLib "@proof_required"
make_lib rtlib RtLib ""

prove() {
  "$lyric_bin" prove --manifest "$work/$1/lyric.toml" "$work/$1/src/app.l"
}

# 1. A discharged precondition; the caller's ensures needs the library's, which a
#    proof_required library has not been proven yet to give (conservative policy).
make_app app_hold AppHold ProvLib provlib 'func f(x: in Int): Int
  requires: x >= 3
{
  ProvLib.sub(x, 2)
}' "@proof_required"
rc="$(run prove app_hold)"
[ "$rc" -eq 0 ] || fail "a discharged precondition is proved"
echo "PASS: a discharged precondition of an imported function is proved"

# 2. A call that breaks the precondition.
make_app app_break AppBreak ProvLib provlib 'func g(): Int {
  ProvLib.sub(1, 5)
}' "@proof_required"
rc="$(run prove app_break)"
[ "$rc" -ne 0 ] || fail "a broken precondition must not be proved"
grep -q "V0008" "$out" "$err" || fail "expected the call's precondition goal to fail (V0008)"
echo "PASS: a call that breaks an imported precondition is refuted"

# 3. The caller's postcondition needs the library's, which is not assumed.
make_app app_post AppPost ProvLib provlib 'func h(x: in Int): Int
  requires: x >= 3
  ensures: result >= 1
{
  ProvLib.sub(x, 2)
}' "@proof_required"
rc="$(run prove app_post)"
[ "$rc" -ne 0 ] || fail "a proof that needs an unproven callee's ensures must fail"
grep -q "postcondition of h" "$out" "$err" || fail "expected the caller's postcondition to fail"
echo "PASS: an unproven callee's postcondition is not assumed by a proof-required caller"

# 4. A runtime-checked library's function: V0002; its axiom function is callable.
make_app app_rt AppRt RtLib rtlib 'func f(x: in Int): Int {
  RtLib.sub(x, 1)
}' "@proof_required"
rc="$(run prove app_rt)"
[ "$rc" -ne 0 ] || fail "calling a runtime-checked function must be refused"
grep -q "V0002" "$err" "$out" || fail "expected V0002"
echo "PASS: a proof-required caller may not call a runtime-checked function (V0002)"

make_app app_ax AppAx RtLib rtlib 'func f(x: in Int): Int
  ensures: result == x
{
  RtLib.trusted(x)
}' "@proof_required"
rc="$(run prove app_ax)"
[ "$rc" -eq 0 ] || fail "an axiom function of a runtime-checked library is callable"
echo "PASS: an @axiom function of a runtime-checked library is callable"

# 5. The same rule at `lyric build` (D1184): the build holds every dependency's interface, so a
#    proof-required package that calls a runtime-checked function of a dependency does not build, and
#    one that calls only its @axiom function does.
rc="$(run "$lyric_bin" build --manifest "$work/app_rt/lyric.toml")"
[ "$rc" -ne 0 ] || fail "building a package that calls a runtime-checked dependency function must fail"
grep -q "V0002" "$out" "$err" || fail "expected V0002 from the build"
echo "PASS: lyric build refuses a proof-required call of a runtime-checked dependency function (V0002)"

rc="$(run "$lyric_bin" build --manifest "$work/app_ax/lyric.toml")"
[ "$rc" -eq 0 ] || fail "building a package that calls only an @axiom dependency function must pass"
echo "PASS: lyric build accepts a proof-required call of an @axiom dependency function"

# 6. A call through a value (D1185): the callee the checker resolved, not a name, so a method of a
#    dependency's record is refused in a proof-required package whatever the call is written as, at
#    `lyric build` and at `lyric prove`.
make_lib_methods() {
  local dir="$1" name="$2" header="$3"
  mkdir -p "$work/$dir/src"
  cat > "$work/$dir/lyric.toml" <<TOML
[package]
name = "$name"
version = "0.1.0"

[project]
name = "$name"
output = "single"
output_assembly = "$name.dll"

[project.packages]
"$name" = "src/lib.l"
TOML
  cat > "$work/$dir/src/lib.l" <<L
$header
package $name

pub record Box {
  n: Int

  func get(self: in Box): Int {
    self.n
  }
}

pub func mk(n: Int): Box {
  Box(n = n)
}
L
  "$lyric_bin" build --manifest "$work/$dir/lyric.toml" > "$out" 2> "$err" || fail "building $name"
}
make_lib_methods mlib MLib ""
make_app app_val AppVal MLib mlib 'func f(): Int {
  val b = MLib.mk(1)
  b.get()
}' "@proof_required"
rc="$(run prove app_val)"
[ "$rc" -ne 0 ] || fail "a method call through a value must be refused at prove"
grep -q "V0002" "$out" "$err" || fail "expected V0002 for the method call at prove"
rc="$(run "$lyric_bin" build --manifest "$work/app_val/lyric.toml")"
[ "$rc" -ne 0 ] || fail "a method call through a value must be refused at build"
grep -q "V0002" "$out" "$err" || fail "expected V0002 for the method call at build"
echo "PASS: a proof-required call of a dependency's method through a value is V0002"

# 7. A function of a dependency used as a value (D1179): the call through the value is the callee's call, so
#    naming a runtime-checked function in a proof-required package is refused as a call of it is, at
#    `lyric build` and at `lyric prove`; an @axiom function is not.  This section exercises only the by-name spelling
#    (`RtLib.sub`), which the mode check's name pass refuses; the typed-IR check (`verifier_iface_self_test.l`) covers
#    the callee the checker resolved however it is written.
make_app app_fnval AppFnVal RtLib rtlib 'func f(x: in Int): Int {
  val g = RtLib.sub
  x
}' "@proof_required"
rc="$(run prove app_fnval)"
[ "$rc" -ne 0 ] || fail "a runtime-checked dependency function used as a value must be refused at prove"
grep -q "V0002" "$out" "$err" || fail "expected V0002 for the function value at prove"
rc="$(run "$lyric_bin" build --manifest "$work/app_fnval/lyric.toml")"
[ "$rc" -ne 0 ] || fail "a runtime-checked dependency function used as a value must be refused at build"
grep -q "V0002" "$out" "$err" || fail "expected V0002 for the function value at build"
echo "PASS: a proof-required use of a runtime-checked dependency function as a value is V0002"

make_app app_fnax AppFnAx RtLib rtlib 'func f(x: in Int): Int {
  val g = RtLib.trusted
  x
}' "@proof_required"
rc="$(run "$lyric_bin" build --manifest "$work/app_fnax/lyric.toml")"
[ "$rc" -eq 0 ] || fail "an @axiom dependency function used as a value must build"
echo "PASS: an @axiom dependency function may be used as a value"

# 8. `Proven` recorded in the interface (docs/70 §10.3, D1187, D1188): a library built with `--prove` records
#    `Proven` per function, so a `@proof_required` caller may assume its postcondition; the same library built
#    without `--prove` (case 3) gives the caller nothing to assume.
# A library that proves: `sub` cannot overflow when `b` is not negative (the `lib` of cases 1-7 is not meant to).
make_provable_lib() {
  local dir="$1" name="$2"
  make_lib "$dir" "$name" ""
  cat > "$work/$dir/src/lib.l" <<L
@proof_required
package $name

pub func sub(a: Int, b: Int): Int
  requires: a >= b and b >= 0
  ensures: result >= 0
  ensures: result == a - b
{
  a - b
}

@axiom
pub func trusted(a: Int): Int
  ensures: result == a
L
}
make_provable_lib provenlib ProvenLib
"$lyric_bin" build --prove --manifest "$work/provenlib/lyric.toml" > "$out" 2> "$err" || fail "building ProvenLib with --prove"
dump="$("$lyric_bin" interface dump "$work/provenlib/bin/ProvenLib.dll" 2> "$err")" || fail "dumping ProvenLib's interface"
grep -q "verifier: lyric-verifier/" <<<"$dump" || fail "the interface header must record the verifier version"
grep -q "proven by lyric-verifier/" <<<"$dump" || fail "a proved function must record Proven"
echo "PASS: lyric build --prove records the verifier version and Proven per function in the interface"

make_app app_proven AppProven ProvenLib provenlib 'func h(x: in Int): Int
  requires: x >= 3
  ensures: result >= 1
{
  ProvenLib.sub(x, 2)
}' "@proof_required"
rc="$(run prove app_proven)"
[ "$rc" -eq 0 ] || fail "a proof-required caller must assume a Proven callee's postcondition"
echo "PASS: a proof-required caller assumes the postcondition of a Proven callee (the same callee built without --prove is not, case 3)"

# `[build] prove = true` asks for the same as `--prove`.
make_provable_lib manifestlib ManifestLib
printf '\n[build]\nprove = true\n' >> "$work/manifestlib/lyric.toml"
"$lyric_bin" build --manifest "$work/manifestlib/lyric.toml" > "$out" 2> "$err" || fail "building ManifestLib with [build] prove"
"$lyric_bin" interface dump "$work/manifestlib/bin/ManifestLib.dll" 2> "$err" | grep -q "proven by lyric-verifier/" ||
  fail "[build] prove = true must record Proven"
echo "PASS: [build] prove = true records Proven"

# A changed callee changes its caller's goal hash: the hash covers the callees' goals.
make_chain() {
  local dir="$1" body="$2"
  mkdir -p "$work/$dir/src"
  cat > "$work/$dir/lyric.toml" <<TOML
[package]
name = "Chain"
version = "0.1.0"

[project]
name = "Chain"
output = "single"
output_assembly = "Chain.dll"

[project.packages]
"Chain" = "src/lib.l"
TOML
  cat > "$work/$dir/src/lib.l" <<L
@proof_required
package Chain

pub func inner(a: Int): Int
  requires: a >= 0 and a <= 1000
  ensures: result >= 1 and result <= 2002
{
  $body
}

pub func outer(a: Int): Int
  requires: a >= 0 and a <= 1000
  ensures: result >= 2
{
  inner(a) + 1
}
L
  "$lyric_bin" build --prove --manifest "$work/$dir/lyric.toml" > "$out" 2> "$err" || fail "building the chain $dir"
}
goals_of() {
  "$lyric_bin" interface dump "$work/$1/bin/Chain.dll" 2> "$err" | grep -A3 "func Chain::$2" | grep -o "goals [0-9a-f]*"
}
make_chain chain1 "a + 1"
make_chain chain2 "a + 2"
[ -n "$(goals_of chain1 outer)" ] || fail "outer must be Proven in the first build"
[ "$(goals_of chain1 inner)" != "$(goals_of chain2 inner)" ] || fail "changing inner must change its goal hash"
[ "$(goals_of chain1 outer)" != "$(goals_of chain2 outer)" ] || fail "changing inner must change outer's goal hash"
echo "PASS: a changed callee changes its caller's goal hash"

# A function that calls a callee whose proof fails is not proven; a library that does not prove does not build.
mkdir -p "$work/badlib/src"
cat > "$work/badlib/lyric.toml" <<TOML
[package]
name = "BadLib"
version = "0.1.0"

[project]
name = "BadLib"
output = "single"
output_assembly = "BadLib.dll"

[project.packages]
"BadLib" = "src/lib.l"
TOML
cat > "$work/badlib/src/lib.l" <<L
@proof_required
package BadLib

pub func wrong(a: Int): Int
  ensures: result > a
{
  a
}
L
rc="$(run "$lyric_bin" build --prove --manifest "$work/badlib/lyric.toml")"
[ "$rc" -ne 0 ] || fail "a library whose proof is refuted must not build with --prove"
echo "PASS: --prove fails the build when a proof is refuted"

# --prove needs a solver (F0056) and a project (F0057).
rc="$(run env PATH=/nonexistent LYRIC_Z3= LYRIC_CVC5= "$lyric_bin" build --prove --manifest "$work/provenlib/lyric.toml")"
[ "$rc" -ne 0 ] || fail "--prove without a solver must fail"
grep -q "F0056" "$err" "$out" || fail "expected F0056 without a solver"
echo "PASS: --prove without a solver is F0056"

rc="$(run "$lyric_bin" build --prove "$work/provenlib/src/lib.l")"
[ "$rc" -ne 0 ] || fail "--prove on a single-file build must fail"
grep -q "F0057" "$err" "$out" || fail "expected F0057 for a single-file --prove"
echo "PASS: --prove on a single-file build is F0057"

# The same on the JVM target: the jar's package interface records the verifier version and Proven (D1187).
cp -r "$work/provenlib" "$work/provenjvm"
rm -rf "$work/provenjvm/bin" "$work/provenjvm/obj"
sed -i 's/output_assembly = "ProvenLib.dll"/output_assembly = "ProvenLib.jar"/' "$work/provenjvm/lyric.toml"
"$lyric_bin" build --prove --target jvm --manifest "$work/provenjvm/lyric.toml" > "$out" 2> "$err" || fail "building ProvenLib with --prove --target jvm"
dump="$("$lyric_bin" interface dump "$work/provenjvm/bin/ProvenLib.jar" 2> "$err")" || fail "dumping the jar's interface"
grep -q "verifier: lyric-verifier/" <<<"$dump" || fail "the jar's interface header must record the verifier version"
grep -q "proven by lyric-verifier/" <<<"$dump" || fail "a proved function must record Proven in the jar"
echo "PASS: lyric build --prove --target jvm records Proven in the jar's interface"
