#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# foreign-impl-e2e.sh: an `impl` of a local interface for a type another
# package declares (#10456, D1657): upcast, direct call, call through the
# interface, a list holding such a value, matching back to the type, `==`, a
# default method, a generic interface and `Self`.  Once as two packages of one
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

impl Holder[Int] for Num {
  func get(): Int = self.n
}

impl Merge for Num {
  func merge(other: in Self): Self = Num(n = self.n + other.n)
  func total(): Int = self.n
}

EOF
  if [ "${2:-}" != "no-generic-target" ]; then
    cat >> "$1" <<'EOF'

impl[T] Holder[T] for Box[T] {
  func get(): T = self.v
}
EOF
  fi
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

func asGreeter(t: in Tag): Greeter = t

func callGreet(g: in Greeter): String = g.greet()

func read(h: in Holder[Int]): Int = h.get()

record Local {
  name: String
}

impl Greeter for Local {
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
  0
}
EOF
  if [ "${2:-}" != "no-generic-target" ]; then
    cat >> "$1" <<'EOF'

func boxedLine(): Unit {
  val boxed: Box[String] = Box(v = "boxed")
  val h: Holder[String] = boxed
  Console.println(h.get())
}
EOF
  else
    cat >> "$1" <<'EOF'

func boxedLine(): Unit {
  Console.println("boxed")
}
EOF
  fi
  # Native does not lower a type test of an interface value yet (#10480).
  if [ "${2:-}" != "no-type-test" ]; then
    cat >> "$1" <<'EOF'

func describe(g: in Greeter): String {
  match g {
    case x is Tag -> "is " + x.label
    case _ -> "no"
  }
}
EOF
  else
    cat >> "$1" <<'EOF'

func describe(g: in Greeter): String {
  if g == asGreeter(Tag(label = "a")) { "is a" } else { "no" }
}
EOF
  fi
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
EOF

mkdir -p "$work/one" "$work/dep/lib" "$work/dep/app"
write_types "$work/one/types/types.l"
write_iface "$work/one/iface/iface.l"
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
"FiApp" = "app"
[dependencies]
"Fi.Lib" = { path = "../lib" }
TOML

# The same programs without the generic-target `impl`, for dotnet (#10477).
cp -R "$work/one" "$work/one-dotnet"
cp -R "$work/dep" "$work/dep-dotnet"
write_iface "$work/one-dotnet/iface/iface.l" no-generic-target
write_app "$work/one-dotnet/app/app.l" no-generic-target
write_iface "$work/dep-dotnet/app/iface/iface.l" no-generic-target
write_app "$work/dep-dotnet/app/app/app.l" no-generic-target

cp -R "$work/one" "$work/one-native"
cp -R "$work/dep" "$work/dep-native"
write_app "$work/one-native/app/app.l" no-type-test
write_app "$work/dep-native/app/app/app.l" no-type-test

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
  if [ "$t" = "dotnet" ]; then
    one="$work/one-dotnet"; dep="$work/dep-dotnet"
    if out="$("$lyric_bin" build --manifest "$work/one/lyric.toml" --target dotnet 2>&1)" || ! grep -qw I0044 <<<"$out"; then
      echo "FAIL: a generic-target foreign impl on dotnet must report I0044 (#10477):"; echo "$out"; fail=1
    else
      echo "PASS: a generic-target foreign impl on dotnet reports I0044"
    fi
  fi
  if [ "$t" = "native" ]; then
    one="$work/one-native"; dep="$work/dep-native"
    if out="$("$lyric_bin" run --manifest "$work/one/lyric.toml" --target native 2>&1)" || ! grep -qw N0007 <<<"$out"; then
      echo "FAIL: a type test of an interface value on native must report N0007 (#10480):"; echo "$out"; fail=1
    else
      echo "PASS: a type test of an interface value on native reports N0007"
    fi
  fi
  run "foreign impl in one project" "$one/lyric.toml" "$t"
  if [ "$t" != "native" ] && ! "$lyric_bin" build --manifest "$dep/lib/lyric.toml" --target "$t" >"$work/lib.$t.log" 2>&1; then
    echo "FAIL: the library did not build on $t"; cat "$work/lib.$t.log"; fail=1; continue
  fi
  run "foreign impl for a path dependency's type" "$dep/app/lyric.toml" "$t"
done
exit $fail
