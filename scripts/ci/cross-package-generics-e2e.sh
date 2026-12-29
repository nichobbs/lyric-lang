#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# cross-package-generics-e2e.sh: three dotnet run-time failures on generics
# whose types cross a package boundary, fixed by building dependency headers
# from typed declarations:
#   #9094  a List of another package's extern type, held in a protected type
#   #9204  a `= newList()` record field default taken from another package
#   #9077  a generic function called on the result of an imported protected
#          type's entry
# The library is built on its own and restored by the application.
#
#   bash scripts/ci/cross-package-generics-e2e.sh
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
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/lib/src" "$work/app/src" "$work/app/tests"

cat > "$work/lib/lyric.toml" <<'TOML'
[package]
name = "Cg.Lib"
version = "0.1.0"
[project]
name = "Cg.Lib"
output = "single"
output_assembly = "CgLib.dll"
[project.packages]
"Cg.Lib" = "src/lib.l"
TOML
cat > "$work/lib/src/lib.l" <<'LYRIC'
@io
package Cg.Lib

import Std.Core
import Std.Collections

pub extern type NBuilder = "System.Text.StringBuilder"

pub func make(): NBuilder {
  NBuilder.new()
}

pub func length(b: in NBuilder): Int {
  b.Length
}

pub record Cfg {
  pub name: String
  pub items: List[String] = newList()
}

pub union MErr {
  case Bad(m: String)
}

pub protected type Client {
  var n: Int = 0
  entry run(): Result[List[Int], MErr] {
    return Ok(newList())
  }
}
LYRIC

cat > "$work/app/lyric.toml" <<'TOML'
[package]
name = "Cg.App"
version = "0.1.0"
[project]
name = "Cg.App"
output = "single"
output_assembly = "CgApp.dll"
[project.packages]
"Cg.App" = "src/app.l"
[project.tests]
"Cg.AppTests" = "tests/tests.l"
[dependencies]
"Cg.Lib" = { path = "../lib" }
TOML
cat > "$work/app/src/app.l" <<'LYRIC'
@io
package Cg.App

import Std.Core
import Std.Collections
import Cg.Lib as Lib

protected type Slot {
  var held: List[Lib.NBuilder] = newList()
  entry hold(b: in Lib.NBuilder) {
    held.add(b)
  }
  entry takeAll(): List[Lib.NBuilder] {
    val taken: List[Lib.NBuilder] = newList()
    for b in held {
      taken.add(b)
    }
    held.clear()
    return taken
  }
}

pub func viaList(): Int {
  val slot = Slot()
  slot.hold(Lib.make())
  var n = 0
  for b in slot.takeAll() {
    n = n + 1 + Lib.length(b)
  }
  n
}

pub func viaDefault(): Int {
  val c = Lib.Cfg(name = "a")
  c.items.add("x")
  c.items.count
}

func codeOf[T](r: in Result[T, Lib.MErr]): String {
  match r {
    case Ok(_) -> "ok"
    case Err(_) -> "err"
  }
}

pub func viaEntry(): String {
  val client = Lib.Client()
  codeOf(client.run())
}
LYRIC
cat > "$work/app/tests/tests.l" <<'LYRIC'
@test_module
package Cg.AppTests

import Std.Core
import Std.Testing
import Cg.App

test "a List of another package's extern type" {
  assertEqualInt(Cg.App.viaList(), 1, "list")
}

test "a newList() field default from another package" {
  assertEqualInt(Cg.App.viaDefault(), 1, "default")
}

test "a generic function on an imported protected entry's result" {
  assertEqual(Cg.App.viaEntry(), "ok", "entry")
}
LYRIC

if ! "$lyric_bin" build --manifest "$work/lib/lyric.toml"; then
  echo "FAIL: the library did not build"
  exit 1
fi
if "$lyric_bin" test --manifest "$work/app/lyric.toml" > "$work/test.log" 2>&1 && grep -q '^# pass  3$' "$work/test.log"; then
  echo "PASS: cross-package generics"
else
  cat "$work/test.log"
  echo "FAIL: cross-package generics"
  exit 1
fi
