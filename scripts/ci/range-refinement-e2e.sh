#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# range-refinement-e2e.sh — inline range types are checked wherever a value
# reaches one (#8031).
#
#   bash scripts/ci/range-refinement-e2e.sh [target...]
#
# Builds one program per target and case: a record field at construction, a
# `.copy` argument, a `var` field assignment, a compound assignment to it, a compound assignment to a range-typed local and an `inout` parameter (`<function> <variable>`), a
# union case payload (declared, or an `Option` instantiated with a range), a
# generic record field the expected instantiation makes a range beside one
# that widens (#7813), an argument through a function value, and a list
# element added, assigned and written in a literal, and an `Option`, a generic
# record and a tuple passed straight as call arguments (#8145).  Each must exit non-zero
# and print the expected `RangeViolated: ... must be in Int range 0 ..= 3`,
# after the in-range use before it and never reaching the line after it.
# A generic of another package that builds a range-typed field, or assigns
# into one, names the field too: the name travels with the body in the
# package's interface (D1734).
# `range_refinement_self_test.l` covers the same cases in-process on dotnet
# and the JVM; native cannot catch a panic, so this runs the program.
# With no arguments it checks dotnet, jvm and native.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; cannot run the range refinement e2e" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

cat > "$work/prelude.l" <<'LYR'
package RangeE2e

import Std.Collections

record Slot {
  i: Int range 0 ..= 3
}

record Dial {
  var level: Int range 0 ..= 3
}

union Cmd {
  case Move(steps: Int range 0 ..= 3)
  case Stop
}

record Duo[A, B] {
  wide: A
  narrow: B
}

func at(n: in Int): Int = n

record BoxV[T] {
  var v: T
}

func mapOne(): Map[String, Int range 0 ..= 3] {
  val m: Map[String, Int range 0 ..= 3] = newMap()
  m.add("k", at(1))
  m
}

func bumpLocal(n: in Int): Int {
  var x: Int range 0 ..= 3 = 1
  x += n
  x
}

func takeOpt(o: in Option[Int range 0 ..= 3]): Int = 1

func takeDuo(d: in Duo[Int, Int range 0 ..= 3]): Int = 1

func takePair(p: in (Int range 0 ..= 3, String)): Int = 1

LYR

# name | the in-range use before | the failing statement | expected message | extra declarations (only that case: a JVM jar with an uncalled `inout` function does not start, #10138)
cases=(
  "field|val ok = Slot(i = at(2))|val bad = Slot(i = at(10))|RangeViolated: Slot field i must be in Int range 0 ..= 3"
  "copy|val ok = Slot(i = at(1)).copy(i = at(2))|val bad = ok.copy(i = at(10))|RangeViolated: Slot field i must be in Int range 0 ..= 3"
  "assign|val d = Dial(level = at(0))|d.level = at(10)|RangeViolated: Dial field level must be in Int range 0 ..= 3"
  "compound|val d = Dial(level = at(3))|d.level += at(1)|RangeViolated: Dial field level must be in Int range 0 ..= 3"
  "localcompound|var x: Int range 0 ..= 3 = at(1)|x += at(10)|RangeViolated: RangeE2e.main x must be in Int range 0 ..= 3"
  "fnlocalcompound|val ok = bumpLocal(at(1))|val bad = bumpLocal(at(10))|RangeViolated: RangeE2e.bumpLocal x must be in Int range 0 ..= 3"
  "inoutcompound|var v: Int range 0 ..= 3 = at(1)|bumpIn(v, at(10))|RangeViolated: RangeE2e.bumpIn x must be in Int range 0 ..= 3|func bumpIn(x: inout Int range 0 ..= 3, n: in Int): Unit {\\n  x += n\\n}\\n"
  "elemcompound|var xs: List[Int range 0 ..= 3] = [at(1)]|xs[0] += at(10)|RangeViolated: element must be in Int range 0 ..= 3"
  "mapcompound|val m = mapOne()|m[\"k\"] += at(10)|RangeViolated: element must be in Int range 0 ..= 3"
  "arraycompound|var a: array[2, Int range 0 ..= 3] = [at(1), at(2)]|a[0] += at(10)|RangeViolated: element must be in Int range 0 ..= 3"
  "genericvar|val ok: BoxV[Int range 0 ..= 3] = BoxV(v = at(3))|val bad: BoxV[Int range 0 ..= 3] = BoxV(v = at(10))|RangeViolated: BoxV field v must be in Int range 0 ..= 3"
  "payload|val ok = Move(steps = at(3))|val bad = Move(steps = at(10))|RangeViolated: Move field steps must be in Int range 0 ..= 3"
  "lambda|val f = { k: Int range 0 ..= 3 -> k }|val bad = f(at(10))|RangeViolated: argument 1 must be in Int range 0 ..= 3"
  "add|var xs: List[Int range 0 ..= 3] = [at(1)]|xs.add(at(10))|RangeViolated: element must be in Int range 0 ..= 3"
  "element|var xs: List[Int range 0 ..= 3] = [at(1)]|xs[0] = at(10)|RangeViolated: element must be in Int range 0 ..= 3"
  "literal|val ok: List[Int range 0 ..= 3] = [at(3)]|val bad: List[Int range 0 ..= 3] = [at(10)]|RangeViolated: element must be in Int range 0 ..= 3"
  "generic|val ok: Duo[Long, Int range 0 ..= 3] = Duo(wide = at(1), narrow = at(3))|val bad: Duo[Long, Int range 0 ..= 3] = Duo(wide = at(1), narrow = at(10))|RangeViolated: Duo field narrow must be in Int range 0 ..= 3"
  "option|val ok: Option[Int range 0 ..= 3] = Some(at(3))|val bad: Option[Int range 0 ..= 3] = Some(at(10))|RangeViolated: Some payload must be in Int range 0 ..= 3"
  "argCase|val ok = takeOpt(Some(at(3)))|val bad = takeOpt(Some(at(10)))|RangeViolated: Some payload must be in Int range 0 ..= 3"
  "argRecord|val ok = takeDuo(Duo(wide = at(1), narrow = at(3)))|val bad = takeDuo(Duo(wide = at(1), narrow = at(10)))|RangeViolated: Duo field narrow must be in Int range 0 ..= 3"
  "argTuple|val ok = takePair((at(3), \"a\"))|val bad = takePair((at(10), \"a\"))|RangeViolated: tuple element 1 must be in Int range 0 ..= 3"
)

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
  local target="$1" name="$2"
  case "$target" in
    dotnet) echo "$work/$target/$name.dll" ;;
    jvm) echo "$work/$target/$name.jar" ;;
    native) echo "$work/$target/$name" ;;
  esac
}

fail=0
for spec in "${cases[@]}"; do
  IFS='|' read -r name before failing expected extra <<<"$spec"
  {
    cat "$work/prelude.l"
    printf '%b' "${extra:-}"
    echo "func main(): Int {"
    echo "  $before"
    echo "  println(\"before\")"
    echo "  $failing"
    echo "  println(\"unreachable\")"
    echo "  return 0"
    echo "}"
  } > "$work/$name.l"
  for target in "${targets[@]}"; do
    out="$(out_name "$target" "$name")"
    mkdir -p "$(dirname "$out")"
    if ! "$lyric_bin" build --target "$target" "$work/$name.l" -o "$out" >"$work/build.log" 2>&1; then
      echo "::error::case '$name' failed to build on --target $target" >&2
      cat "$work/build.log" >&2
      fail=1
      continue
    fi
    set +e
    run_built "$target" "$out" >"$work/run.log" 2>&1
    status=$?
    set -e
    if [[ $status -eq 0 ]]; then
      echo "::error::case '$name' on --target $target exited 0; it must panic" >&2
      cat "$work/run.log" >&2
      fail=1
    elif ! grep -qF "$expected" "$work/run.log"; then
      echo "::error::case '$name' on --target $target: expected '$expected' (exit $status)" >&2
      cat "$work/run.log" >&2
      fail=1
    elif ! grep -q "^before" "$work/run.log" || grep -q "unreachable" "$work/run.log"; then
      echo "::error::case '$name' on --target $target ran the wrong statements around the panic" >&2
      cat "$work/run.log" >&2
      fail=1
    fi
  done
done

# A generic of an imported library, specialised in the application.
mkdir -p "$work/lib/src" "$work/app/src"
cat > "$work/lib/lyric.toml" <<'TOML'
[package]
name = "RangeLib"
version = "0.1.0"

[project]
name = "RangeLib"
output = "single"
output_assembly = "RangeLib.dll"

[project.packages]
"RangeLib" = "src/lib.l"
TOML
cat > "$work/lib/src/lib.l" <<'LYR'
package RangeLib

pub record Slot {
  pub i: Int range 0 ..= 3
}

pub ref record Dial {
  pub var level: Int range 0 ..= 3
}

pub func slotOf[T](tag: in T, n: in Int): Slot = Slot(i = n)

pub func bumpDial[T](tag: in T, d: in Dial, n: in Int): Unit {
  d.level += n
}
LYR
cat > "$work/app/lyric.toml" <<'TOML'
[package]
name = "RangeApp"
version = "0.1.0"

[project]
name = "RangeApp"
output = "single"
output_assembly = "RangeApp.dll"

[project.packages]
"RangeApp" = "src/app.l"

[dependencies]
"RangeLib" = { path = "../lib" }
TOML

imported=(
  "construct|val ok = slotOf(\"a\", 2)|val bad = slotOf(\"a\", 10)|RangeViolated: Slot field i must be in Int range 0 ..= 3"
  "compound|val d = Dial(level = 1)|bumpDial(\"a\", d, 10)|RangeViolated: Dial field level must be in Int range 0 ..= 3"
)
for spec in "${imported[@]}"; do
  IFS='|' read -r name before failing expected <<<"$spec"
  {
    echo "package RangeApp"
    echo
    echo "import RangeLib"
    echo
    echo "func main(): Int {"
    echo "  $before"
    echo "  println(\"before\")"
    echo "  $failing"
    echo "  println(\"unreachable\")"
    echo "  return 0"
    echo "}"
  } > "$work/app/src/app.l"
  for target in "${targets[@]}"; do
    rm -rf "$work/lib/bin" "$work/app/bin" "$work/imported-out"
    mkdir -p "$work/imported-out"
    out="$work/imported-out/$(basename "$(out_name "$target" RangeApp)")"
    # A native build compiles a path dependency from source; the others read its built library.
    if [[ "$target" != native ]] &&
      ! "$lyric_bin" build --manifest "$work/lib/lyric.toml" --target "$target" >"$work/build.log" 2>&1; then
      echo "::error::the imported library failed to build on --target $target" >&2
      cat "$work/build.log" >&2
      fail=1
      continue
    fi
    if ! "$lyric_bin" build --manifest "$work/app/lyric.toml" --target "$target" -o "$out" >"$work/build.log" 2>&1; then
      echo "::error::imported case '$name' failed to build on --target $target" >&2
      cat "$work/build.log" >&2
      fail=1
      continue
    fi
    if [[ "$target" == dotnet ]]; then
      cp "$work/lib/bin/RangeLib.dll" "$work/imported-out/"
    fi
    set +e
    run_built "$target" "$out" >"$work/run.log" 2>&1
    status=$?
    set -e
    if [[ $status -eq 0 ]] || ! grep -qF "$expected" "$work/run.log" ||
      ! grep -q "^before" "$work/run.log" || grep -q "unreachable" "$work/run.log"; then
      echo "::error::imported case '$name' on --target $target: expected '$expected' (exit $status)" >&2
      cat "$work/run.log" >&2
      fail=1
    fi
  done
done

if [[ $fail -ne 0 ]]; then
  exit 1
fi
echo "inline range panics (${#cases[@]} cases, ${#imported[@]} imported) on: ${targets[*]}"
