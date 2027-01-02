#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# release-contracts-e2e.sh — contract checking follows the build profile
# (book chapter 17, section 17.4; #6263).
#
#   bash scripts/ci/release-contracts-e2e.sh [target...]
#
# One program with three violated contracts, built four ways per target:
#
#   debug                      every contract is checked: the internal
#                              `ensures:` fails first and the program panics.
#   --release                  `ensures:` and the `requires:` of non-`pub`
#                              functions are not checked; the `requires:` of a
#                              `pub` function still is, so the program reaches
#                              it and panics there, after printing the
#                              internal results.
#   --release --release-contracts
#                              every contract is checked again.
#   --release, package annotated @runtime_checked(release_contracts = full)
#                              every contract is checked again.
#
# A second set of programs repeats the policy for methods (#8680): one each for
# a record method (of a `pub` and of a private record), an `impl` method whose
# interface method has a `requires:`, and
# a protected-type entry and func.  A record or protected-type member takes its
# type's visibility; an `impl` method is reached through its interface.  In
# each, the `ensures:` and the `requires:` of a non-`pub` member are unchecked in a release build (the program prints
# their results), while a `pub` member's `requires:` and an interface method's
# `requires:` still panic.  A protected type keeps its `invariant:`.
#
# With no arguments it checks dotnet, jvm and native.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
# Absolute, so a `cd` into a scratch project does not lose it (CI passes a
# repo-relative LYRIC_BIN).
case "$lyric_bin" in /*) ;; *) lyric_bin="$REPO_ROOT/$lyric_bin" ;; esac
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; cannot run the release contracts e2e" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

body='
func internalEnsures(n: in Int): Int
  ensures: result > 1000
{
  n * 2
}

func internalRequires(n: in Int): Int
  requires: n > 1000
{
  n
}

pub func publicRequires(n: in Int): Int
  requires: n > 1000
{
  n
}

func main(): Int {
  println("ensures ${internalEnsures(3)}")
  println("internal requires ${internalRequires(5)}")
  println("public requires ${publicRequires(7)}")
  return 0
}
'
printf 'package ReleaseContracts\n%s' "$body" > "$work/plain.l"
printf '@runtime_checked(release_contracts = full)\npackage ReleaseContractsFull\n%s' "$body" > "$work/full.l"

mk_member() {
  # mk_member NAME BODY: write $work/NAME.l as package Members<NAME>.
  printf '%s\n' "package Members$1" "$2" > "$work/$1.l"
}

mk_member record '
record Local {
  n: Int

  func internalRequires(self: in Local): Int
    requires: self.n > 1000
  {
    self.n
  }
}

pub record Counter {
  n: Int

  func ensuresOnly(self: in Counter): Int
    ensures: result > 1000
  {
    self.n * 2
  }

  func publicRequires(self: in Counter): Int
    requires: self.n > 1000
  {
    self.n
  }
}

func main(): Int {
  val c = Counter(n = 3)
  println("ensures ${c.ensuresOnly()}")
  println("internal requires ${Local(n = 3).internalRequires()}")
  println("public requires ${c.publicRequires()}")
  return 0
}'

mk_member protected_pub '
pub protected type Gate {
  var v: Int = 0

  entry open(k: in Int): Int
    requires: k > 1000
  {
    v = k
    k
  }
}

func main(): Int {
  val g = Gate()
  println("before")
  println("open ${g.open(5)}")
  return 0
}'

mk_member impl '
interface Gauge {
  func read(self: in Self): Int
  func poke(self: in Self, k: in Int): Int
    requires: k > 1000
}

record Dial {
  n: Int
}

impl Gauge for Dial {
  func read(self: in Dial): Int
    ensures: result > 1000
  {
    self.n
  }

  func poke(self: in Dial, k: in Int): Int {
    k
  }
}

func main(): Int {
  println("read ${Dial(n = 3).read()}")
  println("poke ${Dial(n = 3).poke(5)}")
  return 0
}'

mk_member inherited '
interface Limited {
  func take(self: in Self, k: in Int): Int
    requires: k > 1000
    ensures: result > 1000
}

record Box {
  n: Int
}

impl Limited for Box {
  func take(self: in Box, k: in Int): Int {
    k - 1000
  }
}

func main(): Int {
  println("before ${Box(n = 1).n}")
  println("ok ${Box(n = 1).take(1500)}")
  println("take ${Box(n = 1).take(5)}")
  return 0
}'

mk_member protected '
protected type Cell {
  var v: Int = 0
  invariant: v >= 0

  entry setAll(k: in Int): Int
    requires: k > 1000
    ensures: result > 1000
  {
    v = k
    k
  }

  func peek(): Int
    ensures: result > 1000
  {
    v
  }

  entry drop(k: in Int): Unit {
    v = v - k
  }
}

func main(): Int {
  val c = Cell()
  println("entry ${c.setAll(5)}")
  println("func ${c.peek()}")
  c.drop(10)
  println("unreachable")
  return 0
}'

mk_member protected_invariant '
protected type Cell {
  var v: Int = 0
  invariant: v >= 0

  entry sub(k: in Int): Unit {
    v = v - k
  }
}

func main(): Int {
  val c = Cell()
  println("before")
  c.sub(1)
  println("unreachable")
  return 0
}'

targets=("$@")
if [[ ${#targets[@]} -eq 0 ]]; then
  targets=(dotnet jvm native)
fi

run_built() {
  local target="$1" out="$2"
  case "$target" in
    dotnet) dotnet "$out" ;;
    jvm) java -jar "$out" ;;
    native) "$out" ;;
  esac
}

out_name() {
  local target="$1" tag="$2"
  case "$target" in
    dotnet) echo "$work/$tag-$target/prog.dll" ;;
    jvm) echo "$work/$tag-$target/prog.jar" ;;
    native) echo "$work/$tag-$target/prog" ;;
  esac
}

fail=0
# check TARGET TAG SOURCE EXPECT-PANIC-TEXT LINES-THAT-MUST-PRINT... -- flags...
check() {
  local target="$1" tag="$2" src="$3" panic="$4" printed="$5"
  shift 5
  local out
  out="$(out_name "$target" "$tag")"
  mkdir -p "$(dirname "$out")"
  local flags=(--target "$target" "$@")
  if ! "$lyric_bin" build "${flags[@]}" "$src" -o "$out" >"$work/build.log" 2>&1; then
    echo "::error::$tag build failed on --target $target" >&2
    cat "$work/build.log" >&2
    fail=1
    return
  fi
  set +e
  run_built "$target" "$out" >"$work/run.log" 2>&1
  local status=$?
  set -e
  if [[ $status -eq 0 ]] || ! grep -q "$panic" "$work/run.log"; then
    echo "::error::$tag on --target $target: expected a panic matching '$panic' (exit $status)" >&2
    cat "$work/run.log" >&2
    fail=1
    return
  fi
  local line
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    if ! grep -qx "$line" "$work/run.log"; then
      echo "::error::$tag on --target $target: expected output line '$line' before the panic" >&2
      cat "$work/run.log" >&2
      fail=1
    fi
  done <<<"$printed"
  if [[ -z "$printed" ]] && grep -q "^ensures \|^internal requires " "$work/run.log"; then
    echo "::error::$tag on --target $target: a contract that must be checked let the program run on" >&2
    cat "$work/run.log" >&2
    fail=1
  fi
}

for target in "${targets[@]}"; do
  shape=()
  if [[ "$target" != native ]]; then
    shape=(--shape portable)
  fi
  check "$target" debug "$work/plain.l" "internalEnsures" ""
  check "$target" release "$work/plain.l" "publicRequires" $'ensures 6\ninternal requires 5' --release "${shape[@]}"
  check "$target" release-keep "$work/plain.l" "internalEnsures" "" --release --release-contracts "${shape[@]}"
  check "$target" release-annotated "$work/full.l" "internalEnsures" "" --release "${shape[@]}"

  # Methods: debug checks the first violated clause; release runs past every
  # elided one and stops at the first clause that is kept.
  check "$target" record-debug "$work/record.l" "ensuresOnly" ""
  check "$target" record-release "$work/record.l" "publicRequires" $'ensures 6\ninternal requires 3' --release "${shape[@]}"
  check "$target" record-release-keep "$work/record.l" "ensuresOnly" "" --release --release-contracts "${shape[@]}"
  check "$target" impl-debug "$work/impl.l" "read" ""
  check "$target" impl-release "$work/impl.l" "poke" $'read 3' --release "${shape[@]}"
  check "$target" inherited-debug "$work/inherited.l" "take" $'before 1'
  check "$target" inherited-release "$work/inherited.l" "take" $'before 1\nok 500' --release "${shape[@]}"
  check "$target" protected-pub-release "$work/protected_pub.l" "open" $'before' --release "${shape[@]}"
  check "$target" protected-debug "$work/protected.l" "setAll" ""
  check "$target" protected-release "$work/protected.l" "nvariant" $'entry 5\nfunc 5' --release "${shape[@]}"
  check "$target" protected-invariant "$work/protected_invariant.l" "invariant" $'before' --release "${shape[@]}"
done

# A generic of a restored library, specialised in the consuming package, follows the CONSUMER's contract policy
# (docs/70 phase 4c part 15): the instance lives in the consumer, so a release build of the consumer does not check the
# library's `ensures:`, and a debug build does.  The library is built once (debug); the consumer is built both ways.
mkdir -p "$work/carried/lib/src" "$work/carried/app/src"
cat > "$work/carried/lib/lyric.toml" <<'EOF2'
[package]
name = "Rel.Lib"
version = "0.1.0"

[project]
name = "Rel.Lib"
output = "single"
output_assembly = "RelLib.dll"

[project.packages]
"RelLib" = "src/lib.l"
EOF2
cat > "$work/carried/lib/src/lib.l" <<'EOF2'
package RelLib

pub func checked[T](x: in T, n: in Int): Int
  ensures: result > 1000
{
  n
}

pub func gated[T](x: in T, n: in Int): Int
  requires: n > 1000
{
  n
}
EOF2
cat > "$work/carried/app/lyric.toml" <<'EOF2'
[package]
name = "Rel.App"
version = "0.1.0"

[project]
name = "Rel.App"
output = "single"
output_assembly = "RelApp.dll"

[project.packages]
"RelApp" = "src/app.l"

[dependencies]
"Rel.Lib" = { path = "../lib" }
EOF2
cat > "$work/carried/app/src/app.l" <<'EOF2'
package RelApp

import RelLib

func main(): Int {
  println("checked ${checked("x", 5)}")
  println("gated ${gated("x", 5)}")
  return 0
}
EOF2
for target in "${targets[@]}"; do
  if [[ "$target" == native ]]; then
    continue
  fi
  "$lyric_bin" build --manifest "$work/carried/lib/lyric.toml" --target "$target" >"$work/build.log" 2>&1 || {
    echo "::error::carried lib build failed on --target $target" >&2
    cat "$work/build.log" >&2
    fail=1
    continue
  }
  for profile in debug release; do
    flags=()
    [[ $profile == release ]] && flags=(--release --shape portable)
    if ! "$lyric_bin" build --manifest "$work/carried/app/lyric.toml" --target "$target" "${flags[@]}" >"$work/build.log" 2>&1; then
      echo "::error::carried app ($profile) build failed on --target $target" >&2
      cat "$work/build.log" >&2
      fail=1
      continue
    fi
    set +e
    if [[ "$target" == dotnet ]]; then
      (cd "$work/carried/app/bin" && dotnet exec RelApp.dll) >"$work/run.log" 2>&1
    else
      (cd "$work/carried/app/bin" && java -jar RelApp.dll) >"$work/run.log" 2>&1
    fi
    status=$?
    set -e
    if [[ $profile == debug ]]; then
      if [[ $status -eq 0 ]] || ! grep -q "PostconditionViolated: RelLib.checked" "$work/run.log"; then
        echo "::error::carried generic (debug) on --target $target: the library's ensures: must be checked (exit $status)" >&2
        cat "$work/run.log" >&2
        fail=1
      fi
    else
      # The `ensures:` is elided; the `requires:` of a `pub` generic is not, so the program stops at `gated`.
      if [[ $status -eq 0 ]] || ! grep -qx "checked 5" "$work/run.log" || ! grep -q "PreconditionViolated: RelLib.gated" "$work/run.log"; then
        echo "::error::carried generic (release) on --target $target: expected 'checked 5' then a panic in gated (exit $status)" >&2
        cat "$work/run.log" >&2
        fail=1
      fi
    fi
  done
done
# Caller-side checks (docs/70 section 10.2): a violated `requires:` of another package of the build names the caller's
# line, in every profile, and a call inside the callee's package keeps the callee's own check.
mkdir -p "$work/caller/src/money" "$work/caller/src/app"
cat > "$work/caller/lyric.toml" <<'EOF2'
[package]
name = "Caller"
version = "0.1.0"

[project]
name = "Caller"
output = "single"
output_assembly = "Caller.dll"

[project.packages]
"Money" = "src/money"
"App" = "src/app"
EOF2
cat > "$work/caller/src/money/money.l" <<'EOF2'
package Money

pub func withdraw(balance: Int, amount: Int): Int
  requires: amount <= balance
{
  balance - amount
}

pub func same[T](x: in T, n: Int): T
  requires: n > 0
{
  x
}

pub func own(a: Int): Int {
  withdraw(a, a + 1)
}

pub func drain(balance: inout Int, amount: Int): Unit
  requires: amount <= balance
{
  balance = balance - amount
}
EOF2
cat > "$work/caller/src/app/app.l" <<'EOF2'
package App

import Std.Core
import Money

func main(): Int {
  println("ok ${withdraw(10, 3)}")
  println("same ${same("x", 1)}")
  println("bad ${withdraw(1, 5)}")
  return 0
}
EOF2
for target in "${targets[@]}"; do
  for profile in debug release; do
    flags=(--target "$target")
    if [[ $profile == release ]]; then
      flags+=(--release)
      [[ "$target" != native ]] && flags+=(--shape portable)
    fi
    rm -rf "$work/caller/bin"
    if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" "${flags[@]}" >"$work/build.log" 2>&1; then
      echo "::error::caller-check ($profile) build failed on --target $target" >&2
      cat "$work/build.log" >&2
      fail=1
      continue
    fi
    set +e
    case "$target" in
      dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
      jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
      native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
    esac
    status=$?
    set -e
    if [[ $status -eq 0 ]] || ! grep -qx "ok 7" "$work/run.log" || ! grep -qx "same x" "$work/run.log" ||
      ! grep -q "PreconditionViolated: Money.withdraw requires amount <= balance, declared at Money/money.l:4 (called at App/app.l:9:" "$work/run.log"; then
      echo "::error::caller-check ($profile) on --target $target: expected the caller's line in the violation (exit $status)" >&2
      cat "$work/run.log" >&2
      fail=1
    fi
  done
done

# A generic callee is checked at the caller too.
sed -i 's/  println("bad ${withdraw(1, 5)}")/  println("bad ${same("y", 0)}")/' "$work/caller/src/app/app.l"
for target in "${targets[@]}"; do
  rm -rf "$work/caller/bin"
  if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
    echo "::error::generic caller-check build failed on --target $target" >&2
    cat "$work/build.log" >&2
    fail=1
    continue
  fi
  set +e
  case "$target" in
    dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
    jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
    native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
  esac
  status=$?
  set -e
  if [[ $status -eq 0 ]] ||
    ! grep -q "PreconditionViolated: Money.same requires n > 0, declared at Money/money.l:10 (called at App/app.l:9:" "$work/run.log"; then
    echo "::error::generic caller-check on --target $target: expected the caller's line (exit $status)" >&2
    cat "$work/run.log" >&2
    fail=1
  fi
done

# A function with an `inout` parameter is checked at the caller too (#10393).
sed -i 's/  println("bad ${same("y", 0)}")/  var left = 3\n  drain(left, 9)/' "$work/caller/src/app/app.l"
for target in "${targets[@]}"; do
  rm -rf "$work/caller/bin"
  if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
    echo "::error::inout caller-check build failed on --target $target" >&2
    cat "$work/build.log" >&2
    fail=1
    continue
  fi
  set +e
  case "$target" in
    dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
    jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
    native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
  esac
  status=$?
  set -e
  if [[ $status -eq 0 ]] ||
    ! grep -q "PreconditionViolated: Money.drain requires amount <= balance, declared at Money/money.l:20 (called at App/app.l:" "$work/run.log"; then
    echo "::error::inout caller-check on --target $target: expected the caller's line (exit $status)" >&2
    cat "$work/run.log" >&2
    fail=1
  fi
done

# A call in a module value's initialiser is checked at the caller too (#10393).
sed -i 's/^func main(): Int {$/val boot: Int = withdraw(1, 9)\n\nfunc main(): Int {/; s/  println("ok ${withdraw(10, 3)}")/  println("boot ${boot}")\n&/' "$work/caller/src/app/app.l"
# `sed` substitutes nothing silently if the earlier cases changed the lines it matches.
if ! grep -q '^val boot: Int' "$work/caller/src/app/app.l"; then
  echo "::error::module-value caller-check: the fixture was not rewritten" >&2
  fail=1
fi
for target in "${targets[@]}"; do
  rm -rf "$work/caller/bin"
  if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
    echo "::error::module-value caller-check build failed on --target $target" >&2
    cat "$work/build.log" >&2
    fail=1
    continue
  fi
  set +e
  case "$target" in
    dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
    jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
    native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
  esac
  status=$?
  set -e
  if [[ $status -eq 0 ]] ||
    ! grep -q "PreconditionViolated: Money.withdraw requires amount <= balance, declared at Money/money.l:4 (called at App/app.l:" "$work/run.log"; then
    echo "::error::module-value caller-check on --target $target: expected the caller's line (exit $status)" >&2
    cat "$work/run.log" >&2
    fail=1
  fi
done

# And a call in a `wire` binding (#10393).
cat > "$work/caller/src/app/app.l" <<'EOF2'
package App

import Std.Core
import Money

wire Boot {
  singleton boot: Int = withdraw(1, 9)
  expose boot
}

func main(): Int {
  println("ok")
  Boot.bootstrap()
  println("boot ${Boot.boot()}")
  return 0
}
EOF2
for target in "${targets[@]}"; do
  rm -rf "$work/caller/bin"
  if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
    echo "::error::wire-binding caller-check build failed on --target $target" >&2
    cat "$work/build.log" >&2
    fail=1
    continue
  fi
  set +e
  case "$target" in
    dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
    jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
    native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
  esac
  status=$?
  set -e
  # App/app.l:7 is the `singleton boot` line of the program above.
  if [[ $status -eq 0 ]] || ! grep -qx "ok" "$work/run.log" ||
    ! grep -q "PreconditionViolated: Money.withdraw requires amount <= balance, declared at Money/money.l:4 (called at App/app.l:7:" "$work/run.log"; then
    echo "::error::wire-binding caller-check on --target $target: expected the caller's line (exit $status)" >&2
    cat "$work/run.log" >&2
    fail=1
  fi
done

# A function with an `out` parameter is checked at the caller too (#10393).
cat >> "$work/caller/src/money/money.l" <<'EOF2'

pub func fill(n: Int, r: out Int): Unit
  requires: n > 0
{
  r = n
}
EOF2
line=$(grep -n "requires: n > 0" "$work/caller/src/money/money.l" | tail -1 | cut -d: -f1)
cat > "$work/caller/src/app/app.l" <<'EOF2'
package App

import Std.Core
import Money

func main(): Int {
  var got: Int
  fill(5, got)
  println("got ${got}")
  fill(0, got)
  return 0
}
EOF2
for target in "${targets[@]}"; do
  rm -rf "$work/caller/bin"
  if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
    echo "::error::out caller-check build failed on --target $target" >&2
    cat "$work/build.log" >&2
    fail=1
    continue
  fi
  set +e
  case "$target" in
    dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
    jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
    native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
  esac
  status=$?
  set -e
  # App/app.l:10 is the `fill(0, got)` line of the program above.
  if [[ $status -eq 0 ]] || ! grep -qx "got 5" "$work/run.log" ||
    ! grep -q "PreconditionViolated: Money.fill requires n > 0, declared at Money/money.l:$line (called at App/app.l:10:" "$work/run.log"; then
    echo "::error::out caller-check on --target $target: expected the caller's line (exit $status)" >&2
    cat "$work/run.log" >&2
    fail=1
  fi
done

# An `out` place indexed by a call cannot be read twice, so the call keeps the callee's own check.
cat > "$work/caller/src/app/app.l" <<'EOF2'
package App

import Std.Core
import Money

func pick(): Int {
  println("picked")
  0
}

func main(): Int {
  var a: array[2, Int]
  fill(0, a[pick()])
  return 0
}
EOF2
for target in "${targets[@]}"; do
  rm -rf "$work/caller/bin"
  if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
    echo "::error::unstable-place caller-check build failed on --target $target" >&2
    cat "$work/build.log" >&2
    fail=1
    continue
  fi
  set +e
  case "$target" in
    dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
    jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
    native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
  esac
  status=$?
  set -e
  if [[ $status -eq 0 ]] || [[ $(grep -cx "picked" "$work/run.log") -ne 1 ]] ||
    ! grep -q "PreconditionViolated: Money.fill requires n > 0" "$work/run.log" || grep -q "called at App/app.l" "$work/run.log"; then
    echo "::error::unstable-place caller-check on --target $target: expected the callee's own check (exit $status)" >&2
    cat "$work/run.log" >&2
    fail=1
  fi
done

# An `async` function is checked at the caller; a `spawn` of one keeps its own check (#10393).
cat >> "$work/caller/src/money/money.l" <<'EOF2'

pub async func later(k: Int): Int
  requires: k > 0
{
  k + 1
}
EOF2
line=$(grep -n "requires: k > 0" "$work/caller/src/money/money.l" | tail -1 | cut -d: -f1)
cat > "$work/caller/src/app/app.l" <<'EOF2'
package App

import Std.Core
import Money

func main(): Int {
  println("got ${await later(4)}")
  scope {
    val t = spawn later(5)
    println("spawned ${await t}")
  }
  println("bare ${later(6)}")
  println("bad ${await later(0)}")
  return 0
}
EOF2
for target in "${targets[@]}"; do
  rm -rf "$work/caller/bin"
  if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
    echo "::error::async caller-check build failed on --target $target" >&2
    cat "$work/build.log" >&2
    fail=1
    continue
  fi
  set +e
  case "$target" in
    dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
    jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
    native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
  esac
  status=$?
  set -e
  if [[ $status -eq 0 ]] || ! grep -qx "got 5" "$work/run.log" || ! grep -qx "spawned 6" "$work/run.log" ||
    ! grep -qx "bare 7" "$work/run.log" ||
    ! grep -q "PreconditionViolated: Money.later requires k > 0, declared at Money/money.l:$line (called at App/app.l:13:" "$work/run.log"; then
    echo "::error::async caller-check on --target $target: expected the caller's line (exit $status)" >&2
    cat "$work/run.log" >&2
    fail=1
  fi
done

# A method of a `pub` record is checked at the caller too (#10393).
cat >> "$work/caller/src/money/money.l" <<'EOF2'

pub record Till {
  cash: Int

  func take(self: in Till, q: in Int): Int
    requires: q <= self.cash
  {
    cash - q
  }
}
EOF2
line=$(grep -n "requires: q <= self.cash" "$work/caller/src/money/money.l" | tail -1 | cut -d: -f1)
cat > "$work/caller/src/app/app.l" <<'EOF2'
package App

import Std.Core
import Money

func main(): Int {
  val t = Till(cash = 10)
  println("left ${t.take(4)}")
  println("bad ${t.take(11)}")
  return 0
}
EOF2
for target in "${targets[@]}"; do
  rm -rf "$work/caller/bin"
  if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
    echo "::error::method caller-check build failed on --target $target" >&2
    cat "$work/build.log" >&2
    fail=1
    continue
  fi
  set +e
  case "$target" in
    dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
    jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
    native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
  esac
  status=$?
  set -e
  # App/app.l:9 is the `t.take(11)` line of the program above.
  if [[ $status -eq 0 ]] || ! grep -qx "left 6" "$work/run.log" ||
    ! grep -q "PreconditionViolated: Money.Till.take requires q <= self.cash, declared at Money/money.l:$line (called at App/app.l:9:" "$work/run.log"; then
    echo "::error::method caller-check on --target $target: expected the caller's line (exit $status)" >&2
    cat "$work/run.log" >&2
    fail=1
  fi
done

# A construction that breaks an invariant names where it was written (#10393).
cat >> "$work/caller/src/money/money.l" <<'EOF2'

pub record Positive {
  v: Int
  invariant: v > 0
}
EOF2
cat > "$work/caller/src/app/app.l" <<'EOF2'
package App

import Std.Core
import Money

func main(): Int {
  val p = Positive(v = 3)
  println("v ${p.v}")
  val q = Positive(v = 0)
  return q.v
}
EOF2
for target in "${targets[@]}"; do
  rm -rf "$work/caller/bin"
  if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
    echo "::error::construction-site build failed on --target $target" >&2
    cat "$work/build.log" >&2
    fail=1
    continue
  fi
  set +e
  case "$target" in
    dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
    jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
    native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
  esac
  status=$?
  set -e
  # App/app.l:9 is the `Positive(v = 0)` line of the program above.
  if [[ $status -eq 0 ]] || ! grep -qx "v 3" "$work/run.log" ||
    ! grep -q "InvariantViolated: Money.Positive invariant v > 0 (constructed at App/app.l:9:" "$work/run.log"; then
    echo "::error::construction-site check on --target $target: expected the construction's line (exit $status)" >&2
    cat "$work/run.log" >&2
    fail=1
  fi
done

# The same for a construction of a generic record and for a `copy`, of a plain and of a generic one.
cat >> "$work/caller/src/money/money.l" <<'EOF2'

pub record Held[T] {
  item: T
  n: Int
  invariant: n > 0
}
EOF2
# Each case is the statements of `main` (the failing one on line 7 or 8) and the type and clause the message names.
site_cases=('val q = Held(item = "a", n = 0)|Money.Held invariant n > 0 (constructed at App/app.l:7:'
  'val p = Positive(v = 3)\n  val q = p.copy(v = 0)|Money.Positive invariant v > 0 (constructed at App/app.l:8:'
  'val p = Held(item = 1, n = 2)\n  val q = p.copy(n = 0)|Money.Held invariant n > 0 (constructed at App/app.l:8:')
for c in "${site_cases[@]}"; do
  printf 'package App\n\nimport Std.Core\nimport Money\n\nfunc main(): Int {\n  %b\n  return 0\n}\n' "${c%%|*}" \
    >"$work/caller/src/app/app.l"
  for target in "${targets[@]}"; do
    rm -rf "$work/caller/bin"
    if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
      echo "::error::construction-site build failed on --target $target" >&2
      cat "$work/build.log" >&2
      fail=1
      continue
    fi
    set +e
    case "$target" in
      dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
      jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
      native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
    esac
    status=$?
    set -e
    if [[ $status -eq 0 ]] || ! grep -qF "InvariantViolated: ${c##*|}" "$work/run.log"; then
      echo "::error::construction-site check on --target $target: expected '${c##*|}' (exit $status)" >&2
      cat "$work/run.log" >&2
      fail=1
    fi
  done
done

# A method of a generic `pub` record is checked at the caller too (#10393).
cat >> "$work/caller/src/money/money.l" <<'EOF2'

pub record Drawer[T] {
  item: T
  cash: Int

  func pull(self: in Drawer[T], q: in Int): T
    requires: q <= self.cash
  {
    self.item
  }
}
EOF2
line=$(grep -n "requires: q <= self.cash" "$work/caller/src/money/money.l" | tail -1 | cut -d: -f1)
cat > "$work/caller/src/app/app.l" <<'EOF2'
package App

import Std.Core
import Money

func main(): Int {
  val d = Drawer(item = "coin", cash = 10)
  println("got ${d.pull(4)}")
  println("bad ${d.pull(11)}")
  return 0
}
EOF2
for target in "${targets[@]}"; do
  rm -rf "$work/caller/bin"
  if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
    echo "::error::generic method caller-check build failed on --target $target" >&2
    cat "$work/build.log" >&2
    fail=1
    continue
  fi
  set +e
  case "$target" in
    dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
    jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
    native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
  esac
  status=$?
  set -e
  # App/app.l:9 is the `d.pull(11)` line of the program above.
  if [[ $status -eq 0 ]] || ! grep -qx "got coin" "$work/run.log" ||
    ! grep -q "PreconditionViolated: Money.Drawer.pull requires q <= self.cash, declared at Money/money.l:$line (called at App/app.l:9:" "$work/run.log"; then
    echo "::error::generic method caller-check on --target $target: expected the caller's line (exit $status)" >&2
    cat "$work/run.log" >&2
    fail=1
  fi
done

# A call through an interface checks the interface method's `requires:` at the caller (#10393).
cat >> "$work/caller/src/money/money.l" <<'EOF2'

pub interface Gauge {
  func set(self: in Self, level: in Int): Int
    requires: level >= 3
}

pub record Dial {
  low: Int
}

impl Gauge for Dial {
  func set(self: in Dial, level: in Int): Int {
    level
  }
}
EOF2
line=$(grep -n "requires: level >= 3" "$work/caller/src/money/money.l" | tail -1 | cut -d: -f1)
cat > "$work/caller/src/app/app.l" <<'EOF2'
package App

import Std.Core
import Money

func main(): Int {
  val g: Gauge = Dial(low = 3)
  println("set ${g.set(4)}")
  println("bad ${g.set(1)}")
  return 0
}
EOF2
for target in "${targets[@]}"; do
  rm -rf "$work/caller/bin"
  if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
    echo "::error::interface caller-check build failed on --target $target" >&2
    cat "$work/build.log" >&2
    fail=1
    continue
  fi
  set +e
  case "$target" in
    dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
    jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
    native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
  esac
  status=$?
  set -e
  # App/app.l:9 is the `g.set(1)` line of the program above.
  if [[ $status -eq 0 ]] || ! grep -qx "set 4" "$work/run.log" ||
    ! grep -q "PreconditionViolated: Money.Gauge.set requires level >= 3, declared at Money/money.l:$line (called at App/app.l:9:" "$work/run.log"; then
    echo "::error::interface caller-check on --target $target: expected the caller's line (exit $status)" >&2
    cat "$work/run.log" >&2
    fail=1
  fi
done

# A direct call of the `impl` method, on the record itself, is checked at the caller too (#10393, D1699).
cat > "$work/caller/src/app/app.l" <<'EOF2'
package App

import Std.Core
import Money

func main(): Int {
  val d = Dial(low = 3)
  println("set ${d.set(4)}")
  println("bad ${d.set(1)}")
  return 0
}
EOF2
for target in "${targets[@]}"; do
  rm -rf "$work/caller/bin"
  if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
    echo "::error::direct impl caller-check build failed on --target $target" >&2
    cat "$work/build.log" >&2
    fail=1
    continue
  fi
  set +e
  case "$target" in
    dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
    jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
    native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
  esac
  status=$?
  set -e
  if [[ $status -eq 0 ]] || ! grep -qx "set 4" "$work/run.log" ||
    ! grep -q "PreconditionViolated: Money.Gauge.set requires level >= 3, declared at Money/money.l:$line (called at App/app.l:9:" "$work/run.log"; then
    echo "::error::direct impl caller-check on --target $target: expected the caller's line (exit $status)" >&2
    cat "$work/run.log" >&2
    fail=1
  fi
done

# So does a clause with a bare sibling call and a method with a `Self` parameter (#10393, D1699).
cat >> "$work/caller/src/money/money.l" <<'EOF2'

pub interface Lift {
  @pure
  func base(self: in Self): Int

  func up(self: in Self, level: in Int): Int
    requires: level > base()

  func join(self: in Self, other: in Self): Int
    requires: other.base() > 0
}

pub record Shaft {
  floor: Int
}

impl Lift for Shaft {
  @pure
  func base(self: in Shaft): Int {
    self.floor
  }

  func up(self: in Shaft, level: in Int): Int {
    level
  }

  func join(self: in Shaft, other: in Shaft): Int {
    other.base()
  }
}
EOF2
upline=$(grep -n "requires: level > base()" "$work/caller/src/money/money.l" | cut -d: -f1)
joinline=$(grep -n "requires: other.base() > 0" "$work/caller/src/money/money.l" | cut -d: -f1)
for probe in up join; do
  if [[ $probe == up ]]; then
    call='s.up(1)'
    want="PreconditionViolated: Money.Lift.up requires level > base(), declared at Money/money.l:$upline (called at App/app.l:9:"
  else
    call='s.join(zero)'
    want="PreconditionViolated: Money.Lift.join requires other.base() > 0, declared at Money/money.l:$joinline (called at App/app.l:9:"
  fi
  cat > "$work/caller/src/app/app.l" <<EOF2
package App

import Std.Core
import Money

func main(): Int {
  val s: Lift = Shaft(floor = 2)
  val zero: Lift = Shaft(floor = 0)
  println("bad \${$call}")
  return 0
}
EOF2
  for target in "${targets[@]}"; do
    rm -rf "$work/caller/bin"
    if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
      echo "::error::$probe caller-check build failed on --target $target" >&2
      cat "$work/build.log" >&2
      fail=1
      continue
    fi
    set +e
    case "$target" in
      dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
      jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
      native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
    esac
    status=$?
    set -e
    if [[ $status -eq 0 ]] || ! grep -qF "$want" "$work/run.log"; then
      echo "::error::$probe caller-check on --target $target: expected the caller's line (exit $status)" >&2
      cat "$work/run.log" >&2
      fail=1
    fi
  done
done

# The clauses an `impl` adds are checked at the caller by an entry of their own, after the interface's (#10393,
# D1699): a bare field name, a bare sibling call and a `Self` argument included.
cat >> "$work/caller/src/money/money.l" <<'EOF2'

pub interface Pump {
  @pure
  func limit(self: in Self): Int

  func run(self: in Self, n: in Int): Int
    requires: n > 0

  func pair(self: in Self, other: in Self): Int

  func drip(self: in Self, n: in Int): Int
}

pub record Tank {
  pub cap: Int
}

impl Pump for Tank {
  @pure
  func limit(self: in Tank): Int {
    self.cap + self.cap
  }

  func run(self: in Tank, n: in Int): Int
    requires: n < limit()
    requires: n <= cap
  {
    n
  }

  func pair(self: in Tank, other: in Tank): Int
    requires: other.cap >= self.cap
  {
    other.cap
  }

  func drip(self: in Tank, n: in Int): Int
    requires: (match n { case k -> k <= cap })
  {
    n
  }
}
EOF2
runline=$(grep -n "requires: n > 0" "$work/caller/src/money/money.l" | tail -1 | cut -d: -f1)
limitline=$(grep -n "requires: n < limit()" "$work/caller/src/money/money.l" | cut -d: -f1)
capline=$(grep -n "requires: n <= cap" "$work/caller/src/money/money.l" | cut -d: -f1)
pairline=$(grep -n "requires: other.cap >= self.cap" "$work/caller/src/money/money.l" | cut -d: -f1)
dripline=$(grep -n "requires: (match n" "$work/caller/src/money/money.l" | cut -d: -f1)
for probe in iface sibling field self binder; do
  case $probe in
    iface) call='t.run(0)'; want="Money.Pump.run requires n > 0, declared at Money/money.l:$runline" ;;
    sibling) call='t.run(20)'; want="Money.Tank.run requires n < limit(), declared at Money/money.l:$limitline" ;;
    field) call='t.run(7)'; want="Money.Tank.run requires n <= cap, declared at Money/money.l:$capline" ;;
    self) call='t.pair(Tank(cap = 1))'; want="Money.Tank.pair requires other.cap >= self.cap, declared at Money/money.l:$pairline" ;;
    binder) call='t.drip(9)'; want="Money.Tank.drip requires (match n { case k -> k <= cap }), declared at Money/money.l:$dripline" ;;
  esac
  cat > "$work/caller/src/app/app.l" <<EOF2
package App

import Std.Core
import Money

func main(): Int {
  val t = Tank(cap = 5)
  println("ran \${t.run(4)}")
  println("bad \${$call}")
  return 0
}
EOF2
  for target in "${targets[@]}"; do
    rm -rf "$work/caller/bin"
    if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
      echo "::error::$probe impl-clause caller-check build failed on --target $target" >&2
      cat "$work/build.log" >&2
      fail=1
      continue
    fi
    set +e
    case "$target" in
      dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
      jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
      native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
    esac
    status=$?
    set -e
    if [[ $status -eq 0 ]] || ! grep -qx "ran 4" "$work/run.log" ||
      ! grep -qF "PreconditionViolated: $want (called at App/app.l:9:" "$work/run.log"; then
      echo "::error::$probe impl-clause caller check on --target $target: expected '$want' (exit $status)" >&2
      cat "$work/run.log" >&2
      fail=1
    fi
  done
done

# An interface in a third package: the record's package and the caller both import it, and a direct call checks the
# interface's clauses and then the `impl`'s (#10393, D1699).
mkdir -p "$work/caller/src/gauges"
sed -i 's|"App" = "src/app"|"App" = "src/app"\n"Gauges" = "src/gauges"|' "$work/caller/lyric.toml"
cat > "$work/caller/src/gauges/gauges.l" <<'EOF2'
package Gauges

pub interface Meter {
  func read(self: in Self, n: in Int): Int
    requires: n > 0
}
EOF2
cat > "$work/caller/src/money/meter.l" <<'EOF2'
package Money

import Gauges

pub record Needle {
  pub top: Int
}

impl Meter for Needle {
  func read(self: in Needle, n: in Int): Int
    requires: n <= top
  {
    n
  }
}
EOF2
readline=$(grep -n "requires: n > 0" "$work/caller/src/gauges/gauges.l" | cut -d: -f1)
topline=$(grep -n "requires: n <= top" "$work/caller/src/money/meter.l" | cut -d: -f1)
for probe in iface impl; do
  case $probe in
    iface) call='m.read(0)'; want="Gauges.Meter.read requires n > 0, declared at Gauges/gauges.l:$readline" ;;
    impl) call='m.read(9)'; want="Money.Needle.read requires n <= top, declared at Money/meter.l:$topline" ;;
  esac
  cat > "$work/caller/src/app/app.l" <<EOF2
package App

import Std.Core
import Money

func main(): Int {
  val m = Needle(top = 5)
  println("ran \${m.read(4)}")
  println("bad \${$call}")
  return 0
}
EOF2
  for target in "${targets[@]}"; do
    rm -rf "$work/caller/bin"
    if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
      echo "::error::third-package $probe caller-check build failed on --target $target" >&2
      cat "$work/build.log" >&2
      fail=1
      continue
    fi
    set +e
    case "$target" in
      dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
      jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
      native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
    esac
    status=$?
    set -e
    if [[ $status -eq 0 ]] || ! grep -qx "ran 4" "$work/run.log" ||
      ! grep -qF "PreconditionViolated: $want (called at App/app.l:9:" "$work/run.log"; then
      echo "::error::third-package $probe caller check on --target $target: expected '$want' (exit $status)" >&2
      cat "$work/run.log" >&2
      fail=1
    fi
  done
done

# Generic interfaces and methods with type parameters get generic entries, through an interface value and on the
# record (#10393, D1699).
cat > "$work/caller/src/money/generic.l" <<'EOF2'
package Money

pub interface Holder[T] {
  @pure
  func count(self: in Self): Int

  func put(self: in Self, x: in T, n: in Int): Int
    requires: n < count()
}

pub interface Taker {
  func take[U](self: in Self, x: in U, n: in Int): Int
    requires: n > 0
}

pub record Crate {
  pub size: Int
}

impl Holder[Int] for Crate {
  @pure
  func count(self: in Crate): Int {
    self.size
  }

  func put(self: in Crate, x: in Int, n: in Int): Int {
    x + n
  }
}

impl Taker for Crate {
  func take[U](self: in Crate, x: in U, n: in Int): Int {
    n
  }
}
EOF2
putline=$(grep -n "requires: n < count()" "$work/caller/src/money/generic.l" | cut -d: -f1)
takeline=$(grep -n "requires: n > 0" "$work/caller/src/money/generic.l" | cut -d: -f1)
for probe in value generic-caller record method method-value; do
  case $probe in
    value) call='viaValue(c, 9)'; want="Money.Holder.put requires n < count(), declared at Money/generic.l:$putline"; at=7 ;;
    generic-caller) call='viaGeneric(c, 1, 9)'; want="Money.Holder.put requires n < count(), declared at Money/generic.l:$putline"; at=11 ;;
    record) call='c.put(1, 9)'; want="Money.Holder.put requires n < count(), declared at Money/generic.l:$putline"; at=22 ;;
    method) call='c.take("a", 0)'; want="Money.Taker.take requires n > 0, declared at Money/generic.l:$takeline"; at=22 ;;
    method-value) call='viaTaker(c)'; want="Money.Taker.take requires n > 0, declared at Money/generic.l:$takeline"; at=15 ;;
  esac
  cat > "$work/caller/src/app/app.l" <<EOF2
package App

import Std.Core
import Money

func viaValue(h: in Holder[Int], n: in Int): Int {
  h.put(1, n)
}

func viaGeneric[T](h: in Holder[T], x: in T, n: in Int): Int {
  h.put(x, n)
}

func viaTaker(t: in Taker): Int {
  t.take("a", 0)
}

func main(): Int {
  val c = Crate(size = 5)
  println("ran \${viaValue(c, 1)} \${viaGeneric(c, 1, 2)} \${c.put(1, 3)} \${c.take("a", 4)}")

  println("bad \${$call}")
  return 0
}
EOF2
  for target in "${targets[@]}"; do
    rm -rf "$work/caller/bin"
    if ! "$lyric_bin" build --manifest "$work/caller/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
      echo "::error::generic $probe caller-check build failed on --target $target" >&2
      cat "$work/build.log" >&2
      fail=1
      continue
    fi
    set +e
    case "$target" in
      dotnet) (cd "$work/caller/bin" && dotnet exec Caller.dll) >"$work/run.log" 2>&1 ;;
      jvm) (cd "$work/caller/bin" && java -jar Caller.dll) >"$work/run.log" 2>&1 ;;
      native) (cd "$work/caller/bin" && ./Caller.dll) >"$work/run.log" 2>&1 ;;
    esac
    status=$?
    set -e
    if [[ $status -eq 0 ]] || ! grep -qx "ran 2 3 4 4" "$work/run.log" ||
      ! grep -qF "PreconditionViolated: $want (called at App/app.l:$at:" "$work/run.log"; then
      echo "::error::generic $probe caller check on --target $target: expected '$want' at line $at (exit $status)" >&2
      cat "$work/run.log" >&2
      fail=1
    fi
  done
done

# The same across a path dependency: a built library on dotnet, read from its interface; compiled from source into the
# consumer on JVM and native (native also as separately compiled objects, where the entry points must be exported).
mkdir -p "$work/caller-dep/lib/src" "$work/caller-dep/app/src"
cat > "$work/caller-dep/lib/lyric.toml" <<'EOF2'
[package]
name = "Lyric.Lib"
version = "0.1.0"

[project]
name = "Lyric.Lib"

[project.packages]
"Lib" = "src/lib.l"
EOF2
cat > "$work/caller-dep/lib/src/lib.l" <<'EOF2'
package Lib

pub func half(n: Int): Int
  requires: n >= 0
{
  n / 2
}

pub func keep[T](value: in T, n: Int): T
  requires: n >= 0
{
  value
}
EOF2
cat > "$work/caller-dep/app/lyric.toml" <<'EOF2'
[package]
name = "CallerDep"
version = "0.1.0"

[project]
name = "CallerDep"
output = "single"
output_assembly = "CallerDep.dll"

[project.packages]
"CallerDep" = "src/app.l"

[dependencies]
"Lyric.Lib" = { path = "../lib" }
EOF2
# A generic function's entries are generic too, so the caller check takes the call's type arguments.
for probe in plain generic; do
  case $probe in
    plain)
      call='half(-1)'
      okcall='half(10)'
      ok="ok 5"
      want="PreconditionViolated: Lib.half requires n >= 0, declared at Lib/lib.l:4 (called at CallerDep/app.l:" ;;
    generic)
      call='keep("b", -1)'
      okcall='keep("a", 1)'
      ok="ok a"
      want="PreconditionViolated: Lib.keep requires n >= 0, declared at Lib/lib.l:10 (called at CallerDep/app.l:" ;;
  esac
  cat > "$work/caller-dep/app/src/app.l" <<EOF2
package CallerDep

import Std.Core
import Lib

func main(): Int {
  println("ok \${$okcall}")
  println("bad \${$call}")
  return 0
}
EOF2
  for target in "${targets[@]}"; do
    modes=(source)
    [[ "$target" == native ]] && modes+=(objects)
    for mode in "${modes[@]}"; do
      rm -rf "$work/caller-dep/app/bin"
      if [[ "$target" == dotnet ]]; then
        "$lyric_bin" build --manifest "$work/caller-dep/lib/lyric.toml" >"$work/build.log" 2>&1 || {
          cat "$work/build.log" >&2
          fail=1
          continue
        }
      fi
      "$lyric_bin" restore --manifest "$work/caller-dep/app/lyric.toml" >"$work/build.log" 2>&1 || {
        cat "$work/build.log" >&2
        fail=1
        continue
      }
      prebuilt=()
      [[ $mode == objects ]] && prebuilt=(LYRIC_NATIVE_PREBUILT=objects)
      if ! env "${prebuilt[@]}" "$lyric_bin" build --manifest "$work/caller-dep/app/lyric.toml" --target "$target" \
        >"$work/build.log" 2>&1; then
        echo "::error::$probe path-dependency caller check ($mode) build failed on --target $target" >&2
        cat "$work/build.log" >&2
        fail=1
        continue
      fi
      set +e
      case "$target" in
        dotnet) (cd "$work/caller-dep/app/bin" && dotnet exec CallerDep.dll) >"$work/run.log" 2>&1 ;;
        jvm) (cd "$work/caller-dep/app/bin" && java -jar CallerDep.dll) >"$work/run.log" 2>&1 ;;
        native) (cd "$work/caller-dep/app/bin" && ./CallerDep.dll) >"$work/run.log" 2>&1 ;;
      esac
      status=$?
      set -e
      if [[ $status -eq 0 ]] || ! grep -qx "$ok" "$work/run.log" ||
        ! grep -qF "$want" "$work/run.log"; then
        echo "::error::$probe path-dependency caller check ($mode) on --target $target: expected the caller's line (exit $status)" >&2
        cat "$work/run.log" >&2
        fail=1
      fi
    done
  done
done

# An interface's `requires:` and `ensures:` may call a private helper of the interface's own package, which the
# implementing package cannot name, on every target and through a built dependency (#9162).
mkdir -p "$work/iface-dep/lib/src" "$work/iface-dep/app/src"
cat > "$work/iface-dep/lib/lyric.toml" <<'EOF2'
[package]
name = "Lyric.IfaceLib"
version = "0.1.0"

[project]
name = "Lyric.IfaceLib"

[project.packages]
"Iface" = "src/iface.l"
EOF2
cat > "$work/iface-dep/lib/src/iface.l" <<'EOF2'
package Iface

@pure
func positive(n: Int): Bool {
  n > 0
}

@pure
func small(n: Int): Bool {
  n < 100
}

pub interface Store {
  func put(self: in Self, n: Int): Int
    requires: positive(n)
    ensures: small(result)
}

pub interface Lift {
  @pure
  func base(self: in Self): Int

  func up(self: in Self, level: in Int): Int
    requires: level > base()
    ensures: forall (k: Int) where k > level { k > base() }

  func join(self: in Self, other: in Self): Int
    requires: other.base() > 0
}
EOF2
cat > "$work/iface-dep/app/lyric.toml" <<'EOF2'
[package]
name = "IfaceDep"
version = "0.1.0"

[project]
name = "IfaceDep"
output = "single"
output_assembly = "IfaceDep.dll"

[project.packages]
"IfaceDep" = "src/app.l"

[dependencies]
"Lyric.IfaceLib" = { path = "../lib" }
EOF2
for case in "0:PreconditionViolated: IfaceDep.Counter.put requires positive(n)" \
  "200:PostconditionViolated: IfaceDep.Counter.put ensures small(result)"; do
  arg="${case%%:*}"
  expected="${case#*:}"
  cat > "$work/iface-dep/app/src/app.l" <<EOF2
package IfaceDep

import Std.Core
import Iface

record Counter {
  base: Int
}

impl Store for Counter {
  func put(self: in Counter, n: Int): Int {
    self.base + n
  }
}

func main(): Int {
  val s: Store = Counter(base = 1)
  println("ok \${s.put(2)}")
  println("bad \${s.put($arg)}")
  return 0
}
EOF2
  for target in "${targets[@]}"; do
   # Native also links the dependency as separately compiled objects, which must export the interface's entry points.
   modes=(source)
   [[ "$target" == native ]] && modes+=(objects)
   for mode in "${modes[@]}"; do
    rm -rf "$work/iface-dep/app/bin"
    prebuilt=()
    [[ $mode == objects ]] && prebuilt=(LYRIC_NATIVE_PREBUILT=objects)
    if ! { "$lyric_bin" build --manifest "$work/iface-dep/lib/lyric.toml" &&
      env "${prebuilt[@]}" "$lyric_bin" build --manifest "$work/iface-dep/app/lyric.toml" --target "$target"; } >"$work/build.log" 2>&1; then
      echo "::error::interface private-helper build ($mode) failed on --target $target" >&2
      cat "$work/build.log" >&2
      fail=1
      continue
    fi
    set +e
    case "$target" in
      dotnet) (cd "$work/iface-dep/app/bin" && dotnet exec IfaceDep.dll) >"$work/run.log" 2>&1 ;;
      jvm) (cd "$work/iface-dep/app/bin" && java -jar IfaceDep.dll) >"$work/run.log" 2>&1 ;;
      native) (cd "$work/iface-dep/app/bin" && ./IfaceDep.dll) >"$work/run.log" 2>&1 ;;
    esac
    status=$?
    set -e
    want="$expected"
    # A call through the interface is checked at the caller, against the built library too.
    if [[ "$arg" == 0 ]]; then
      want="PreconditionViolated: Iface.Store.put requires positive(n), declared at Iface/iface.l:15 (called at IfaceDep/app.l:"
    fi
    if [[ $status -eq 0 ]] || ! grep -qx "ok 3" "$work/run.log" || ! grep -qF "$want" "$work/run.log"; then
      echo "::error::interface private-helper check ($mode) on --target $target: expected '$want' (exit $status)" >&2
      cat "$work/run.log" >&2
      fail=1
    fi
   done
  done
done

# The sibling-call and `Self`-parameter entries of a built library are read from its interface too (#10393, D1699).
# `up` also carries a quantified clause reading `self`: the consumer places it beside the bound variable, and the
# TIR verifier checks the result.
upline=$(grep -n "requires: level > base()" "$work/iface-dep/lib/src/iface.l" | cut -d: -f1)
joinline=$(grep -n "requires: other.base() > 0" "$work/iface-dep/lib/src/iface.l" | cut -d: -f1)
for probe in up join; do
  if [[ $probe == up ]]; then
    call='s.up(1)'
    want="PreconditionViolated: Iface.Lift.up requires level > base(), declared at Iface/iface.l:$upline (called at IfaceDep/app.l:"
  else
    call='s.join(zero)'
    want="PreconditionViolated: Iface.Lift.join requires other.base() > 0, declared at Iface/iface.l:$joinline (called at IfaceDep/app.l:"
  fi
  cat > "$work/iface-dep/app/src/app.l" <<EOF2
package IfaceDep

import Std.Core
import Iface

record Shaft {
  floor: Int
}

impl Lift for Shaft {
  @pure
  func base(self: in Shaft): Int {
    self.floor
  }

  func up(self: in Shaft, level: in Int): Int {
    level
  }

  func join(self: in Shaft, other: in Shaft): Int {
    other.floor
  }
}

func main(): Int {
  val s: Lift = Shaft(floor = 2)
  val zero: Lift = Shaft(floor = 0)
  println("bad \${$call}")
  return 0
}
EOF2
  for target in "${targets[@]}"; do
    rm -rf "$work/iface-dep/app/bin"
    if ! { "$lyric_bin" build --manifest "$work/iface-dep/lib/lyric.toml" &&
      LYRIC_VERIFY_IR=1 "$lyric_bin" build --manifest "$work/iface-dep/app/lyric.toml" --target "$target"; } >"$work/build.log" 2>&1; then
      echo "::error::$probe built-library build failed on --target $target" >&2
      cat "$work/build.log" >&2
      fail=1
      continue
    fi
    set +e
    case "$target" in
      dotnet) (cd "$work/iface-dep/app/bin" && dotnet exec IfaceDep.dll) >"$work/run.log" 2>&1 ;;
      jvm) (cd "$work/iface-dep/app/bin" && java -jar IfaceDep.dll) >"$work/run.log" 2>&1 ;;
      native) (cd "$work/iface-dep/app/bin" && ./IfaceDep.dll) >"$work/run.log" 2>&1 ;;
    esac
    status=$?
    set -e
    if [[ $status -eq 0 ]] || ! grep -qF "$want" "$work/run.log"; then
      echo "::error::$probe built-library caller check on --target $target: expected '$want' (exit $status)" >&2
      cat "$work/run.log" >&2
      fail=1
    fi
  done
done

if [[ $fail -ne 0 ]]; then
  exit 1
fi
echo "contracts follow the build profile on: ${targets[*]}"
