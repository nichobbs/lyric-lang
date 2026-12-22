#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# stdlib-release-layout-e2e.sh: the standard library read through its package
# interfaces (docs/70 phase 5c, D1551).
#
# A release install has no lyric-stdlib/std source tree.  This builds the
# programs below with the lyric binary and the installed Lyric.Stdlib*.dll
# bundle copied into an isolated directory (no lyric-stdlib/std anywhere on
# the walk up from the binary or the working directory, no LYRIC_STD_PATH),
# so the compiler reads Std.* from the interfaces the assembly embeds and
# specialises its generic functions from the bodies those interfaces carry:
#   - Std.Core.unwrapOr (a union generic), Std.Collections mapKeys/mapGet (the
#     kernel Map), Std.Sort.sort (a generic with an `ensures:` clause over
#     private generic helpers) and a List program reached through
#     Std.Collections' whole import of Std.CollectionsHost (#7617);
#   - the same in a one-package project.
#
#   bash scripts/ci/stdlib-release-layout-e2e.sh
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
lyric_dir="$(cd "$(dirname "$lyric_bin")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# The release layout: the binary and every compiled library, no stdlib source.
release="$work/release"
mkdir -p "$release"
cp -r "$lyric_dir"/. "$release"/
bin="$release/$(basename "$lyric_bin")"
fail=0

check() {
  local name="$1" expected="$2" dll="$3"
  local got
  got="$(cd "$(dirname "$dll")" && dotnet exec "$dll" 2>&1)"
  if [ "$got" != "$expected" ]; then
    echo "::error::stdlib-release-layout $name: expected '$expected', got '$got'" >&2
    fail=1
  else
    echo "ok: $name"
  fi
}

build() {
  local name="$1" src="$2"
  local dir="$work/$name"
  mkdir -p "$dir"
  printf '%s\n' "$src" > "$dir/$name.l"
  (cd "$dir" && unset LYRIC_STD_PATH && "$bin" build "$name.l" -o "$name.dll") >"$dir/build.log" 2>&1 || {
    echo "::error::stdlib-release-layout $name: build failed" >&2
    cat "$dir/build.log" >&2
    fail=1
    return 1
  }
  check "$name" "$3" "$dir/$name.dll"
}

build unwrap 'package Unwrap
import Std.Core
func main(): Int {
  val none: Option[Int] = None
  val some: Option[Int] = Some(value = 7)
  println(unwrapOr(none, 42))
  println(unwrapOr(some, 0))
  0
}' $'42\n7'

build maps 'package Maps
import Std.Core
import Std.Collections
func main(): Int {
  val m: Map[String, Int] = newMap()
  m.add("a", 1)
  m.add("b", 2)
  println(mapKeys(m).count)
  println(unwrapOr(mapGet(m, "b"), -1))
  println(unwrapOr(mapGet(m, "z"), -1))
  0
}' $'2\n2\n-1'

build sorted 'package Sorted
import Std.Core
import Std.Sort
func cmp(a: Int, b: Int): Int {
  if a < b { -1 } else if a > b { 1 } else { 0 }
}
func main(): Int {
  val s = sort([5, 3, 9, 1, 4], cmp)
  println(s.length)
  println(s[0])
  println(s[4])
  0
}' $'5\n1\n9'

build listviacollections 'package ListViaCollections
import Std.Collections
func main(): Int {
  val xs: List[Int] = newList()
  xs.add(42)
  println(toString(xs[0]))
  0
}' '42'

# A one-package project.
proj="$work/project"
mkdir -p "$proj/src"
cat > "$proj/lyric.toml" <<'TOML'
[package]
name = "Rel.Proj"
version = "0.1.0"

[project]
name = "Rel.Proj"
output = "single"
output_assembly = "Proj.dll"

[project.packages]
"Rel.Proj" = "src/main.l"
TOML
cat > "$proj/src/main.l" <<'LYRIC'
package Rel.Proj
import Std.Core
func main(): Int {
  val o: Option[Int] = None
  println(unwrapOr(o, 42))
  0
}
LYRIC
(cd "$proj" && unset LYRIC_STD_PATH && "$bin" build) >"$proj/build.log" 2>&1 || {
  echo "::error::stdlib-release-layout project: build failed" >&2
  cat "$proj/build.log" >&2
  fail=1
}
projdll="$(find "$proj" -name Proj.dll | head -1)"
if [ -n "$projdll" ]; then
  check project '42' "$projdll"
else
  echo "::error::stdlib-release-layout project: Proj.dll not produced" >&2
  fail=1
fi
# `--target jvm` in the same layout: the build links the installed
# Lyric.Stdlib.Jvm.jar, copies it beside the output and names it relative to it,
# so the output runs after the whole directory is moved, from a path with a
# space in it (D1559).
if [ ! -f "$release/Lyric.Stdlib.Jvm.jar" ]; then
  echo "::error::stdlib-release-layout jvm: Lyric.Stdlib.Jvm.jar is not beside the binary" >&2
  exit 1
fi
jvmdir="$work/jvm build"
mkdir -p "$jvmdir"
cp "$work/unwrap/unwrap.l" "$jvmdir/unwrap.l"
if (cd "$jvmdir" && unset LYRIC_STD_PATH && "$bin" build --target jvm unwrap.l -o "unwrap.jar") >"$jvmdir/build.log" 2>&1; then
  if [ ! -f "$jvmdir/Lyric.Stdlib.Jvm.jar" ]; then
    echo "::error::stdlib-release-layout jvm: the stdlib jar was not copied beside the output" >&2
    fail=1
  fi
  mv "$jvmdir" "$work/jvm moved"
  got="$(cd "$work" && java -jar "jvm moved/unwrap.jar" 2>/dev/null)"
  if [ "$got" != $'42\n7' ]; then
    echo "::error::stdlib-release-layout jvm: expected '42 7', got '$got'" >&2
    fail=1
  else
    echo "ok: jvm"
  fi
else
  echo "::error::stdlib-release-layout jvm: build failed" >&2
  cat "$jvmdir/build.log" >&2
  fail=1
fi
exit "$fail"
