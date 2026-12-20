#!/usr/bin/env bash
# Moved verbatim from the ci.yml step "Cross-package const inlining (#2592 restored-dep consts)" (it ran under `bash -e`).
set -e
set -euo pipefail
lyric_bin="bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin"
  exit 1
fi
work="$(mktemp -d)"
mkdir -p "$work/constdep/src" "$work/app/src"
cat > "$work/constdep/lyric.toml" <<'TOML'
[package]
name = "constdep"
version = "0.1.0"
[project]
name = "ConstDep"
output_assembly = "Lyric.ConstDep.dll"
[project.packages]
"ConstDep" = "src"
TOML
cat > "$work/constdep/src/constdep.l" <<'LYR'
package ConstDep
pub val ANSWER: Int = 0x002A
LYR
cat > "$work/app/lyric.toml" <<'TOML'
[package]
name = "app"
version = "0.1.0"
[project]
name = "App"
[project.packages]
"App" = "src"
[dependencies]
constdep = { path = "../constdep" }
TOML
cat > "$work/app/src/app.l" <<'LYR'
package App
import ConstDep
import Std.Console as Console
func main(): Unit {
  Console.println(toString(ANSWER))
}
LYR
"$lyric_bin" build --manifest "$work/constdep/lyric.toml"
"$lyric_bin" build --manifest "$work/app/lyric.toml"
got="$(cd "$work/app/bin" && dotnet App.dll | tr -d '\r\n')"
echo "consumer printed: '$got'"
if [ "$got" != "42" ]; then
  echo "::error::cross-package const inlining returned '$got', expected '42'"
  exit 1
fi
echo "cross-package pub val inlines through restored-dep contract metadata"
