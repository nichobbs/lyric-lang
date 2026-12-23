#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# build-output-name-e2e.sh — `lyric build -o other.dll` names the file, not the
# assembly: the assembly keeps the manifest's `output_assembly` (D1531, #9342).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/build-output-name-e2e.sh
#
# A library is built with `-o` to a different file name, the file is placed where
# its consumer resolves it by the manifest's name, and the consumer runs.  Before
# the fix the assembly was named after the `-o` file and the run failed with a
# FileNotFoundException.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; cannot run build-output-name e2e" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/dep/src" "$work/app/src"
cat > "$work/dep/lyric.toml" <<'TOML'
[package]
name = "namedep"
version = "0.1.0"
[project]
name = "NameDep"
output_assembly = "Lyric.NameDep.dll"
[project.packages]
"NameDep" = "src"
TOML
cat > "$work/dep/src/dep.l" <<'LYR'
package NameDep
pub func answer(): Int { 42 }
LYR
cat > "$work/app/lyric.toml" <<'TOML'
[package]
name = "nameapp"
version = "0.1.0"
[project]
name = "NameApp"
[project.packages]
"NameApp" = "src"
[dependencies]
namedep = { path = "../dep" }
TOML
cat > "$work/app/src/app.l" <<'LYR'
package NameApp
import Std.Core
import NameDep
func main(): Int {
  println(toString(answer()))
  0
}
LYR

"$lyric_bin" build --manifest "$work/dep/lyric.toml" -o "$work/elsewhere/renamed-by-the-caller.dll" > "$work/dep.log" 2>&1 || {
  cat "$work/dep.log" >&2
  echo "::error::building the dependency with -o failed" >&2
  exit 1
}
mkdir -p "$work/dep/bin"
cp "$work/elsewhere/renamed-by-the-caller.dll" "$work/dep/bin/Lyric.NameDep.dll"
"$lyric_bin" build --manifest "$work/app/lyric.toml" > "$work/app.log" 2>&1 || {
  cat "$work/app.log" >&2
  echo "::error::building the consumer failed" >&2
  exit 1
}
cp "$work/dep/bin/Lyric.NameDep.dll" "$work/app/bin/"
got="$(cd "$work/app/bin" && dotnet NameApp.dll 2>&1 | tail -1 | tr -d '\r\n')" || true
if [ "$got" != "42" ]; then
  echo "::error::the consumer of a dependency built with -o printed '$got' (expected 42)" >&2
  exit 1
fi
echo "PASS: -o names the file, the assembly keeps the manifest's name"

# A directory in `output_assembly` places the file under `bin/` and is no part of the assembly's name.
mkdir -p "$work/nested/src" "$work/nestedapp/src"
cat > "$work/nested/lyric.toml" <<'TOML'
[package]
name = "nesteddep"
version = "0.1.0"
[project]
name = "NestedDep"
output_assembly = "out/NestedDep.dll"
[project.packages]
"NestedDep" = "src"
TOML
cat > "$work/nested/src/dep.l" <<'LYR'
package NestedDep
pub func answer(): Int { 43 }
LYR
cat > "$work/nestedapp/lyric.toml" <<'TOML'
[package]
name = "nestedapp"
version = "0.1.0"
[project]
name = "NestedApp"
[project.packages]
"NestedApp" = "src"
[dependencies]
nesteddep = { path = "../nested" }
TOML
cat > "$work/nestedapp/src/app.l" <<'LYR'
package NestedApp
import Std.Core
import NestedDep
func main(): Int {
  println(toString(answer()))
  0
}
LYR
"$lyric_bin" build --manifest "$work/nested/lyric.toml" > "$work/nested.log" 2>&1 || {
  cat "$work/nested.log" >&2
  echo "::error::building a dependency with a directory in output_assembly failed" >&2
  exit 1
}
"$lyric_bin" build --manifest "$work/nestedapp/lyric.toml" > "$work/nested.log" 2>&1 || {
  cat "$work/nested.log" >&2
  echo "::error::building the consumer of a dependency with a directory in output_assembly failed" >&2
  exit 1
}
got="$(cd "$work/nestedapp/bin" && dotnet NestedApp.dll 2>&1 | tail -1 | tr -d '\r\n')" || true
if [ "$got" != "43" ]; then
  echo "::error::the consumer of a dependency with a directory in output_assembly printed '$got' (expected 43)" >&2
  exit 1
fi
echo "PASS: a directory in output_assembly is no part of the assembly's name"
