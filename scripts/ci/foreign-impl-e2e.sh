#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# foreign-impl-e2e.sh: an `impl` of a local interface for a type another
# package declares (#10456, D1657): upcast, direct call, call through the
# interface, a list holding such a value, matching back to the type, `==`, a
# default method, a generic interface and `Self`.  Also impls for distinct and range types, local and foreign (#10509).  Once as two packages of one
# project with a third that only consumes them, and once with the type in a
# path dependency.
#
#   bash scripts/ci/foreign-impl-e2e.sh [target...]   (default: dotnet jvm; native is run by native-backend-self-tests.sh)
# LYRIC_BIN overrides the binary (default: the AOT build for BUILD_CONFIG).
# ---------------------------------------------------------------------------
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::lyric binary not found at $lyric_bin" >&2
  exit 1
fi
targets=("$@")
if [ ${#targets[@]} -eq 0 ]; then targets=(dotnet jvm); fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

write_types() {
  mkdir -p "$(dirname "$1")"
  cat > "$1" <<'EOF'
package Fi.Types

pub record Tag {
  pub label: String
}

pub record Num {
  pub n: Int
}

pub record Box[T] {
  pub v: T
}

pub type Code = Int range 0 ..= 100

pub type Nick = String

pub record Cell[T] {
  pub v: T
}

pub record Crate[T] {
  pub v: T
}

pub alias CrateOf[T] = Crate[T]

pub func makeCrate(v: in Int): Crate[Int] = Crate(v = v)

pub record Both[A, B] {
  pub a: A
  pub b: B
}

pub interface Peek[T] {
  func peek(): T
}

impl[T] Peek[T] for Box[T] {
  func peek(): T = self.v
}
EOF
}

write_iface() {
  mkdir -p "$(dirname "$1")"
  cat > "$1" <<'EOF'
package Fi.Iface

import Fi.Types

pub interface Greeter {
  func greet(): String
  func shout(): String = self.greet() + "!"
}

// A generic marker interface, implemented twice for one type (#10491).
pub interface Marker[T] { }

impl Marker[Int] for Tag { }

impl Marker[String] for Tag { }

pub interface Holder[T] {
  func get(): T
}

pub interface Merge {
  func merge(other: in Self): Self
  func total(): Int
}

impl Greeter for Tag {
  func greet(): String = "tag " + self.label
}

// The targets below are spelled through an alias and qualified (#10490).
alias Number = Fi.Types.Num

impl Holder[Int] for Number {
  func get(): Int = self.n
}

impl Greeter for Code {
  func greet(): String = "code " + toString(self)
}

impl Greeter for Nick {
  func greet(): String = "nick " + toString(self)
}

impl Merge for Fi.Types.Num {
  func merge(other: in Self): Self = Num(n = self.n + other.n)
  func total(): Int = self.n
}

impl[T] Holder[T] for Box[T] {
  func get(): T = self.v
}

// A generic alias of another package's type as the target (#10516).
alias CellOf[T] = Fi.Types.Cell[T]

impl[T] Holder[T] for CellOf[T] {
  func get(): T = self.v
}

// A generic alias another package declares, whose right-hand side is written in that package's scope (#10516).
impl[T] Holder[T] for CrateOf[T] {
  func get(): T = self.v
}

impl[A, B] Holder[B] for Both[A, B] {
  func get(): B = self.b
}
EOF
}

# A package with its own `Tag` implementing for another package's `Tag`: the qualified target stays the foreign one (#10499).
write_shadow() {
  mkdir -p "$(dirname "$1")"
  cat > "$1" <<'EOF'
package Fi.Shadow

import Fi.Types

record Tag {
  n: Int
}

interface Named {
  func name(): String
}

impl Named for Fi.Types.Tag {
  func name(): String = "named " + self.label
}

// The local `Tag` and `Fi.Types.Tag` are different impl targets (#10512).
impl Named for Tag {
  func name(): String = "own " + toString(self.n)
}

pub func shadowLine(): String {
  val own = Tag(n = 2)
  val foreign: Named = Fi.Types.Tag(label = "s")
  val local: Named = own
  foreign.name() + " " + local.name()
}
EOF
}

# A package that imports a generic alias and not the type it stands for, beside a type of that name of its own (#10516).
write_only() {
  mkdir -p "$(dirname "$1")"
  cat > "$1" <<'EOF'
package Fi.Only

import Fi.Types.{CrateOf, makeCrate}

record Crate[T] {
  other: T
}

interface Boxed[T] {
  func unbox(): T
}

impl[T] Boxed[T] for CrateOf[T] {
  func unbox(): T = self.v
}

pub func onlyLine(): String {
  val own: Crate[Int] = Crate(other = 1)
  val c = makeCrate(17)
  val b: Boxed[Int] = c
  toString(b.unbox()) + " " + toString(c.unbox() + own.other - 1)
}
EOF
}

write_app() {
  mkdir -p "$(dirname "$1")"
  cat > "$1" <<'EOF'
package FiApp

import Std.Core
import Std.Collections
import Std.Console as Console
import Fi.Iface
import Fi.Types
import Fi.Shadow
import Fi.Only

func asGreeter(t: in Tag): Greeter = t

func callGreet(g: in Greeter): String = g.greet()

func read(h: in Holder[Int]): Int = h.get()

func intMarked(m: in Marker[Int]): String = "int"

func stringMarked(m: in Marker[String]): String = "string"

record Local {
  name: String
}

impl Marker[Int] for Local { }

impl Marker[String] for Local { }

impl Greeter for FiApp.Local {
  func greet(): String = "local " + self.name
}

func main(): Int {
  val t = Tag(label = "a")
  Console.println(t.greet())
  Console.println(t.shout())
  val g: Greeter = t
  Console.println(g.greet())
  Console.println(g.shout())
  Console.println(callGreet(t))
  val all: List[Greeter] = newList()
  all.add(t)
  all.add(Local(name = "l"))
  for each in all {
    Console.println(describe(each))
    Console.println(each.greet())
  }
  Console.println(toString(g == asGreeter(Tag(label = "a"))))
  Console.println(toString(g == asGreeter(Tag(label = "b"))))
  Console.println(toString(read(Num(n = 4))))
  val m: Merge = Num(n = 1)
  Console.println(toString(m.merge(Num(n = 2)).total()))
  Console.println(toString(Num(n = 2).merge(Num(n = 3)).total()))
  boxedLine()
  distinctLines()
  Console.println(shadowLine())
  Console.println(intMarked(t) + " " + stringMarked(t))
  val own = Local(name = "m")
  Console.println(intMarked(own) + " " + stringMarked(own))
  Console.println(onlyLine())
  0
}

type Score = Long

type Alias = String

type Weight = Float

impl Greeter for Weight {
  func greet(): String = "weight " + toString(self)
}

impl Greeter for Score {
  func greet(): String = "score " + toString(self)
}

impl Greeter for Alias {
  func greet(): String = "alias " + toString(self)
}

impl Merge for Score {
  func merge(other: in Self): Self = Score.from(self.toLong() + other.toLong())
  func total(): Int = self.toLong().toInt()
}

func distinctLines(): Unit {
  val code = Code.from(7)
  val score = Score.from(40i64)
  Console.println(code.greet())
  Console.println(score.shout())
  Console.println(Alias.from("z").greet())
  val gs: List[Greeter] = newList()
  gs.add(code)
  gs.add(score)
  gs.add(Nick.from("n"))
  gs.add(Alias.from("a"))
  for each in gs {
    Console.println(callGreet(each))
  }
  val g: Greeter = code
  val h: Greeter = Code.from(7)
  val i: Greeter = Code.from(8)
  Console.println(toString(g == h))
  Console.println(toString(g == i))
  val a: Greeter = Alias.from("a")
  val b: Greeter = Alias.from("a")
  Console.println(toString(a == b))
  val m: Merge = score
  Console.println(toString(m.merge(Score.from(2i64)).total()))
  Console.println(toString(score.merge(Score.from(5i64)).total()))
  Console.println(callGreet(Weight.from(2.5f32)))
}

func boxedLine(): Unit {
  val boxed: Box[String] = Box(v = "boxed")
  val h: Holder[String] = boxed
  Console.println(h.get())
  val number: Box[Int] = Box(v = 7)
  val hn: Holder[Int] = number
  Console.println(toString(hn.get()))
  val both: Both[String, Int] = Both(a = "x", b = 9)
  val hb: Holder[Int] = both
  Console.println(toString(hb.get()))
  val cell: Holder[Int] = Cell(v = 3)
  Console.println(toString(cell.get()))
  val crate: Holder[Int] = Crate(v = 11)
  Console.println(toString(crate.get()))
  // Direct calls: of a foreign generic impl, and of a dependency's generic impl beside its type (#10484).
  Console.println(boxed.get())
  Console.println(toString(number.get()))
  Console.println(toString(both.get()))
  Console.println(boxed.peek())
  Console.println(toString(number.peek()))
}
EOF
  cat >> "$1" <<'EOF'

func describe(g: in Greeter): String {
  match g {
    case x is Tag -> "is " + x.label
    case _ -> "no"
  }
}
EOF
}

cat > "$work/expected" <<'EOF'
tag a
tag a!
tag a
tag a!
tag a
is a
tag a
no
local l
true
false
4
3
5
boxed
7
9
3
11
boxed
7
9
boxed
7
code 7
score 40!
alias z
code 7
score 40
nick n
alias a
true
false
true
42
45
weight 2.5
named s own 2
int string
int string
17 17
EOF

mkdir -p "$work/one" "$work/dep/lib" "$work/dep/app"
write_types "$work/one/types/types.l"
write_iface "$work/one/iface/iface.l"
write_shadow "$work/one/shadow/shadow.l"
write_only "$work/one/only/only.l"
write_app "$work/one/app/app.l"
cat > "$work/one/lyric.toml" <<'TOML'
[package]
name = "Fi.One"
version = "0.1.0"
[project]
name = "Fi.One"
output = "single"
output_assembly = "FiOne.dll"
[project.packages]
"Fi.Types" = "types"
"Fi.Iface" = "iface"
"Fi.Shadow" = "shadow"
"Fi.Only" = "only"
"FiApp" = "app"
TOML

write_types "$work/dep/lib/src/types.l"
cat > "$work/dep/lib/lyric.toml" <<'TOML'
[package]
name = "Fi.Lib"
version = "0.1.0"
[project]
name = "Fi.Lib"
output = "single"
output_assembly = "FiLib.dll"
[project.packages]
"Fi.Types" = "src/types.l"
TOML
write_iface "$work/dep/app/iface/iface.l"
write_shadow "$work/dep/app/shadow/shadow.l"
write_only "$work/dep/app/only/only.l"
write_app "$work/dep/app/app/app.l"
cat > "$work/dep/app/lyric.toml" <<'TOML'
[package]
name = "Fi.App"
version = "0.1.0"
[project]
name = "Fi.App"
output = "single"
output_assembly = "FiApp.dll"
[project.packages]
"Fi.Iface" = "iface"
"Fi.Shadow" = "shadow"
"Fi.Only" = "only"
"FiApp" = "app"
[dependencies]
"Fi.Lib" = { path = "../lib" }
TOML


fail=0
run() {
  local label="$1" manifest="$2" t="$3"
  local out
  out="$("$lyric_bin" run --manifest "$manifest" --target "$t" 2>&1)"
  if [ "$(echo "$out" | tail -n "$(wc -l < "$work/expected")")" != "$(cat "$work/expected")" ]; then
    echo "FAIL: $label on $t:"; echo "$out"; fail=1
  else
    echo "PASS: $label on $t"
  fi
}
for t in "${targets[@]}"; do
  one="$work/one"; dep="$work/dep"
  run "foreign impl in one project" "$one/lyric.toml" "$t"
  if [ "$t" != "native" ] && ! "$lyric_bin" build --manifest "$dep/lib/lyric.toml" --target "$t" >"$work/lib.$t.log" 2>&1; then
    echo "FAIL: the library did not build on $t"; cat "$work/lib.$t.log"; fail=1; continue
  fi
  run "foreign impl for a path dependency's type" "$dep/app/lyric.toml" "$t"
done
exit $fail
