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
cat > "$work/lib/src/lib.l" <<'EOF'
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
