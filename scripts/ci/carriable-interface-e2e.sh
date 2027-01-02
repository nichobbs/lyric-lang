#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# carriable-interface-e2e.sh - a restored library's contracts, invariants and `pub` defaults that use `match`, value blocks,
# lambdas and interface method calls are carried by its package interface and behave in the consumer as in the library
# (#10299, D1561); a default the interface cannot carry is I0015 in the library.
#
# A JVM path dependency is compiled from source (#6771), so this is a `--target dotnet` check.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/carriable-interface-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d "${TMPDIR:-/tmp}/carriable.XXXXXX")"
trap 'rm -rf "$work"' EXIT

manifest() {
  cat <<TOML
[package]
name = "$1"
version = "0.1.0"

[project]
name = "$1"
output = "single"
output_assembly = "$1.dll"

[project.packages]
"$1" = "src/main.l"
TOML
}

mkdir -p "$work/lib/src" "$work/app/src" "$work/bad/src" "$work/out"
manifest CarryLib > "$work/lib/lyric.toml"
cat > "$work/lib/src/main.l" <<'LYRIC'
package CarryLib

import Std.Core

pub interface Sized {
  @pure
  func size(): Int
}

pub record Two {
  n: Int
}

impl Sized for Two {
  @pure
  func size(): Int {
    self.n
  }
}

pub func two(n: in Int): Sized {
  Two(n = n)
}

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

  func get(): Int {
    n
  }
}

pub func unbox[S](b: in Box, x: in S): S {
  x
}

pub func peek[T](c: in Cell[T], x: in T): T {
  x
}

pub func sized[S](s: in Sized, x: in S): S
  requires: s.size() > 0
{
  x
}

pub func inLambda[S](n: in Int, x: in S): S
  requires: {
    ->
    val y = n + 1
    y > 1
  }()
{
  x
}

pub func inBlock[S](n: in Int, x: in S): S
  requires: if n > 0 { val y = n; y > 0 } else { false }
{
  x
}

pub func inArm[S](n: in Option[Int], x: in S): S
  requires: match n {
    case Some(v) -> v > 0
    case None -> false
  }
{
  x
}

pub func apply(n: in Int, f: in (Int) -> Int = { k: Int -> k + 1 }): Int {
  f(n)
}

pub func pick(n: in Int = match Some(value = 4) {
  case Some(v) -> v + 1
  case None -> 0
}): Int {
  n
}

pub record Cfg {
  size: Int = if true { val s = 6; s } else { 0 }
}
LYRIC

{ manifest CarryApp; printf '\n[dependencies]\n"CarryLib" = { path = "../lib" }\n'; } > "$work/app/lyric.toml"
cat > "$work/app/src/main.l" <<'LYRIC'
package CarryApp

import Std.Core
import CarryLib

func main(): Unit {
  println(unbox(makeBox(1), "a"))
  val c: Cell[String] = Cell()
  println(peek(c, "b"))
  println(toString(c.get()))
  println(sized(two(1), "c"))
  println(inLambda(1, "d"))
  println(inBlock(1, "e"))
  println(inArm(Some(value = 1), "f"))
  println(toString(apply(1)))
  println(toString(pick()))
  println(toString(Cfg().size))
  println(inArm(Some(value = 0), "unreachable"))
}
LYRIC

"$lyric_bin" build --manifest "$work/lib/lyric.toml" >/dev/null
"$lyric_bin" build --manifest "$work/app/lyric.toml" -o "$work/out/CarryApp.dll" >/dev/null
cp "$work/lib/bin/CarryLib.dll" "$work/out/"
set +e
got="$(cd "$work/out" && dotnet exec CarryApp.dll 2> err.log)"
rc=$?
set -e
want=$'a\nb\n1\nc\nd\ne\nf\n2\n5\n6'
if [ "$got" != "$want" ] || [ "$rc" = 0 ] || ! grep -q "PreconditionViolated: CarryLib.inArm" "$work/out/err.log"; then
  echo "::error::carried contracts or defaults misbehaved (rc=$rc)"
  printf '%s\n' "$got"
  cat "$work/out/err.log"
  exit 1
fi

# A consumer fills a dot-named function's default from the library's interface (#10299).
mkdir -p "$work/dot/src" "$work/dotapp/src" "$work/dotout"
manifest DotLib > "$work/dot/lyric.toml"
cat > "$work/dot/src/main.l" <<'LYRIC'
package DotLib

pub record Box {
  n: Int
}

pub func Box.plus(self: in Box, k: in Int = 7): Int {
  self.n + k
}
LYRIC
{ manifest DotApp; printf '\n[dependencies]\n"DotLib" = { path = "../dot" }\n'; } > "$work/dotapp/lyric.toml"
cat > "$work/dotapp/src/main.l" <<'LYRIC'
package DotApp

import Std.Core
import DotLib

func main(): Unit {
  println(toString(Box(n = 1).plus()))
}
LYRIC
"$lyric_bin" build --manifest "$work/dot/lyric.toml" >/dev/null
"$lyric_bin" build --manifest "$work/dotapp/lyric.toml" -o "$work/dotout/DotApp.dll" >/dev/null
cp "$work/dot/bin/DotLib.dll" "$work/dotout/"
got="$(cd "$work/dotout" && dotnet exec DotApp.dll)"
[ "$got" = 8 ] || { echo "::error::dot-named default: got '$got', want 8"; exit 1; }

# A consumer's call of a library function whose aspect reads `call.caller` reports the consumer's position (D1720).
mkdir -p "$work/where/src" "$work/whereapp/src" "$work/whereout"
manifest WhereLib > "$work/where/lyric.toml"
cat > "$work/where/src/main.l" <<'LYRIC'
package WhereLib

import Std.Core

aspect Where {
  matches: name in { whereFrom, whereOf }
  around(args) -> ret {
    ret = match call.caller {
      case Some(at) -> at.file + ":" + toString(at.line)
      case None -> proceed(args)
    }
  }
}

// `name in` takes no dotted names, so the dot-named function has an aspect of its own.
aspect WhereBox {
  matches: name like "Box.*"
  around(args) -> ret {
    ret = match call.caller {
      case Some(at) -> at.file + ":" + toString(at.line)
      case None -> proceed(args)
    }
  }
}

pub func whereFrom(): String {
  "no caller"
}

pub func whereOf[T](value: in T): String {
  "no caller"
}

pub record Box {
  pub size: Int
}

pub func Box.tell(self: in Box): String {
  "no caller"
}
LYRIC
{ manifest WhereApp; printf '\n[dependencies]\n"WhereLib" = { path = "../where" }\n'; } > "$work/whereapp/lyric.toml"
cat > "$work/whereapp/src/main.l" <<'LYRIC'
package WhereApp

import Std.Core
import WhereLib

func main(): Unit {
  println(whereFrom())
  val f: () -> String = whereFrom
  println(f())
  println(whereOf(1))
  println(whereOf("a"))
  println(Box(size = 1).tell())
}
LYRIC
"$lyric_bin" build --manifest "$work/where/lyric.toml" >/dev/null
"$lyric_bin" build --manifest "$work/whereapp/lyric.toml" -o "$work/whereout/WhereApp.dll" >/dev/null
cp "$work/where/bin/WhereLib.dll" "$work/whereout/"
got="$(cd "$work/whereout" && dotnet exec WhereApp.dll)"
want=$'main.l:7\nno caller\nmain.l:10\nmain.l:11\nmain.l:12'
[ "$got" = "$want" ] || { echo "::error::call.caller across packages: got '$got', want '$want'"; exit 1; }
"$lyric_bin" build --manifest "$work/where/lyric.toml" --target jvm >/dev/null
"$lyric_bin" build --manifest "$work/whereapp/lyric.toml" --target jvm >/dev/null
got="$(cd "$work/whereapp/bin" && java -jar WhereApp.dll)"
[ "$got" = "$want" ] || { echo "::error::call.caller across packages on jvm: got '$got', want '$want'"; exit 1; }

# What a consumer evaluates may read the library's private `val`s and call its private functions: defaults, generic
# bodies and generic contracts (#10319).  The interface declares them hidden.
mkdir -p "$work/priv/src" "$work/privapp/src" "$work/privout"
manifest PrivLib > "$work/priv/lyric.toml"
cat > "$work/priv/src/main.l" <<'LYRIC'
package PrivLib

val base: Int = 100
val greeting: String = "hi"
val computed: Int = make()

func make(): Int {
  5
}

pub func literal(x: in Int = base + 1): Int {
  x
}

pub func text(x: in String = greeting): String {
  x
}

pub func built(x: in Int = computed): Int {
  x
}

pub func called(x: in Int = make() + 1): Int {
  x
}

pub func inBody[T](x: in T): Int {
  base + computed
}

pub func inContract[T](x: in T, n: in Int): T
  requires: n < base
{
  x
}
LYRIC
{ manifest PrivApp; printf '\n[dependencies]\n"PrivLib" = { path = "../priv" }\n'; } > "$work/privapp/lyric.toml"
cat > "$work/privapp/src/main.l" <<'LYRIC'
package PrivApp

import Std.Core
import PrivLib

func main(): Unit {
  println(toString(literal()))
  println(text())
  println(toString(built()))
  println(toString(called()))
  println(toString(inBody("a")))
  println(inContract("ok", 1))
}
LYRIC
"$lyric_bin" build --manifest "$work/priv/lyric.toml" >/dev/null
"$lyric_bin" build --manifest "$work/privapp/lyric.toml" -o "$work/privout/PrivApp.dll" >/dev/null
cp "$work/priv/bin/PrivLib.dll" "$work/privout/"
got="$(cd "$work/privout" && dotnet exec PrivApp.dll)"
[ "$got" = $'101\nhi\n5\n6\n105\nok' ] || { echo "::error::private reads across packages: got '$got'"; exit 1; }

manifest BadLib > "$work/bad/lyric.toml"
cat > "$work/bad/src/main.l" <<'LYRIC'
package BadLib

pub func count(n: in Int = if true {
  var a = 1
  a
} else {
  0
}): Int {
  n
}
LYRIC
if "$lyric_bin" build --manifest "$work/bad/lyric.toml" > "$work/bad.log" 2>&1; then
  cat "$work/bad.log"; echo "::error::a default the interface cannot carry built"; exit 1
fi
grep -q "I0015.*parameter 'n' of BadLib::count" "$work/bad.log" || { cat "$work/bad.log"; echo "::error::not I0015"; exit 1; }

echo "carriable interface e2e: ok"
