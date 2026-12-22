#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# heldback-generic-e2e.sh - a generic of a restored library that cannot be specialised in the consumer (docs/70 section 9.4,
# D1548).
#
# The library's free generic `mk` has a contract its interface cannot carry (a `var` in it, D1561).  A consumer that calls it
# cannot be built: the failure is I0008 naming the generic, not I0004.  A consumer that only calls a member of the generic
# type builds and runs, because the producer's reified method serves the call.
#
# A JVM path dependency is compiled from source (#6771), so this is a `--target dotnet` check.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/heldback-generic-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d "${TMPDIR:-/tmp}/heldback-generic.XXXXXX")"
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

mkdir -p "$work/lib/src" "$work/held/src" "$work/member/src"
manifest HeldLib > "$work/lib/lyric.toml"
cat > "$work/lib/src/main.l" <<'LYRIC'
package HeldLib

pub protected type Cell[T] {
  var v: Int = 1
  invariant: v >= 0

  func get(): Int {
    v
  }
}

pub func mk[T](x: T): Cell[T]
  requires: if true { var a = 1; a > 0 } else { false }
{
  Cell()
}

pub func mkInt(): Cell[Int] {
  Cell()
}
LYRIC

for app in held member; do
  { manifest "$([ "$app" = held ] && echo HeldApp || echo MemberApp)"; printf '\n[dependencies]\n"HeldLib" = { path = "../lib" }\n'; } > "$work/$app/lyric.toml"
done
cat > "$work/held/src/main.l" <<'LYRIC'
package HeldApp

import Std.Core
import HeldLib

func main(): Int {
  val c: Cell[String] = mk("a")
  println(toString(c.get()))
  0
}
LYRIC
cat > "$work/member/src/main.l" <<'LYRIC'
package MemberApp

import Std.Core
import HeldLib

func main(): Int {
  val c = mkInt()
  println(toString(c.get()))
  0
}
LYRIC

"$lyric_bin" build --manifest "$work/lib/lyric.toml" >/dev/null

mkdir -p "$work/out"
if "$lyric_bin" build --manifest "$work/held/lyric.toml" -o "$work/out/HeldApp.dll" > "$work/held.log" 2>&1; then
  cat "$work/held.log"; echo "::error::a held-back free generic was built"; exit 1
fi
grep -q "I0008.*HeldLib::mk(T)" "$work/held.log" || { cat "$work/held.log"; echo "::error::the failure is not I0008 naming HeldLib::mk"; exit 1; }

"$lyric_bin" build --manifest "$work/member/lyric.toml" -o "$work/out/MemberApp.dll" >/dev/null
cp "$work/lib/bin/HeldLib.dll" "$work/out/"
got="$(cd "$work/out" && dotnet exec MemberApp.dll)"
[ "$got" = "1" ] || { echo "::error::the held-back member call printed '$got', not 1"; exit 1; }

echo "heldback generic e2e: ok"
