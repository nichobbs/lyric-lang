#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-satellite-transitive-e2e.sh: a published native library reached through a source dependency (#10642).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/native-satellite-transitive-e2e.sh
#
# A program links a published library that a path or workspace dependency of it uses, a library built on such a
# dependency is published and consumed, and two versions reached only through source dependencies are refused.
# The feed is a local folder; nothing leaves the machine.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
: "${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
lyric_bin="$(cd "$(dirname "$LYRIC_BIN")" && pwd)/$(basename "$LYRIC_BIN")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
feed="$work/feed"
mkdir -p "$feed"
export NUGET_PACKAGES="$work/packages"
triple="$(clang -print-effective-triple | sed 's/-pc-linux-gnu$/-unknown-linux-gnu/')"
case "$triple" in
  *apple*) triple="$(echo "$triple" | sed -E 's/(x86_64|arm64)-apple-.*/\1-apple-darwin/; s/^arm64/aarch64/')" ;;
esac

fail() { # message, log
  [ -n "${2:-}" ] && cat "$2"
  echo "::error::$1"
  exit 1
}

nuget_config() { # dir
  printf '<?xml version="1.0" encoding="utf-8"?>\n<configuration><packageSources><clear /><add key="local" value="%s" /></packageSources></configuration>\n' \
    "$feed" > "$1/nuget.config"
}

# library <dir> <name> <version> <source body> [dependency lines]
library() {
  mkdir -p "$1/src"
  nuget_config "$1"
  cat > "$1/lyric.toml" <<TOML
[package]
name = "$2"
version = "$3"
targets = ["dotnet", "native"]

[project]
name = "$2"
output_assembly = "$2.dll"

[project.packages]
"$2" = "src/lib.l"

[native]
publish_triples = ["$triple"]

[dependencies]
${5:-}
TOML
  printf 'package %s\n\nimport Std.Core\n%s\n' "$2" "$4" > "$1/src/lib.l"
}

# app <dir> <import> <call> [dependency lines]
app() {
  mkdir -p "$1/src"
  nuget_config "$1"
  cat > "$1/lyric.toml" <<TOML
[package]
name = "Tr.App"
version = "0.1.0"
targets = ["native"]

[project]
name = "Tr.App"
output_assembly = "app"

[project.packages]
"Tr.App" = "src/main.l"

[dependencies]
$4
TOML
  cat > "$1/src/main.l" <<LYRIC
package Tr.App

import Std.Core
import Std.Console as Console
import $2 as D

func main(): Int {
  Console.println(toString(D.$3()))
  0
}
LYRIC
}

publish() { # dir
  "$lyric_bin" restore --manifest "$1/lyric.toml" --target native >"$work/restore.log" 2>&1 \
    || fail "restoring $1 failed" "$work/restore.log"
  "$lyric_bin" build --manifest "$1/lyric.toml" >"$work/build.log" 2>&1 || fail "building $1 failed" "$work/build.log"
  "$lyric_bin" publish --manifest "$1/lyric.toml" --registry "$feed" --api-key local >"$work/publish.log" 2>&1 \
    || fail "publishing $1 failed" "$work/publish.log"
}

run_app() { # dir expected label
  "$lyric_bin" build --manifest "$1/lyric.toml" --target native >"$work/app.log" 2>&1 || fail "$3: the build failed" "$work/app.log"
  out="$("$1/bin/app")"
  [ "$out" = "$2" ] || fail "$3: the program printed '$out', not '$2'" "$work/app.log"
}

library "$work/lib" Tr.Lib 0.1.0 'pub func two(): Int { 2 }'
publish "$work/lib"

# A path dependency that uses a published library, restored and built by the program.
library "$work/mid" Tr.Mid 0.1.0 'import Tr.Lib as L
pub func four(): Int { L.two() + L.two() }' '"Tr.Lib" = "0.1.0"'
app "$work/path-app" Tr.Mid four '"Tr.Mid" = { path = "../mid" }'
"$lyric_bin" restore --manifest "$work/path-app/lyric.toml" --target native >"$work/restore.log" 2>&1 \
  || fail "restoring the program failed" "$work/restore.log"
grep -q "Tr.Lib" "$work/path-app/lyric.lock" || fail "the program's lock does not record Tr.Lib" "$work/restore.log"
run_app "$work/path-app" 4 "path dependency"
# The build restores by itself, the lock being absent.
rm "$work/path-app/lyric.lock"
rm -rf "$work/path-app/bin"
run_app "$work/path-app" 4 "path dependency, auto-restore"
# A shaped build is refused, naming the library the dependency uses (#10640).
if "$lyric_bin" build --manifest "$work/path-app/lyric.toml" --target native --triple wasm32-wasi --shape component \
    --no-restore >"$work/shape.log" 2>&1; then
  fail "a wasm32 component linked a published library" "$work/shape.log"
fi
grep -q "error\[B0086\]: a --shape component build cannot consume the published native library 'Tr.Lib'" "$work/shape.log" \
  || fail "the component shape was refused for another reason" "$work/shape.log"

# The same through a workspace member.
ws="$work/ws"
mkdir -p "$ws"
printf '[workspace]\n' > "$ws/lyric.toml"
library "$ws/mid" Tr.Mid 0.1.0 'import Tr.Lib as L
pub func four(): Int { L.two() + L.two() }' '"Tr.Lib" = "0.1.0"'
app "$ws/app" Tr.Mid four '"Tr.Mid" = { workspace = true }'
run_app "$ws/app" 4 "workspace dependency"

# A library on top of the workspace member: published with it, and consumed by a program that names only the top one.
library "$ws/top" Tr.Top 0.1.0 'import Tr.Mid as M
pub func eight(): Int { M.four() + M.four() }' '"Tr.Mid" = { workspace = true }'
publish "$ws/mid"
publish "$ws/top"
app "$work/top-app" Tr.Top eight '"Tr.Top" = "0.1.0"'
run_app "$work/top-app" 8 "published library over a workspace dependency"

# Two versions reached only through source dependencies are refused until the program declares one.
library "$work/lib2" Tr.Lib 0.2.0 'pub func two(): Int { 2 }'
publish "$work/lib2"
library "$work/other" Tr.Other 0.1.0 'import Tr.Lib as L
pub func six(): Int { L.two() * 3 }' '"Tr.Lib" = "0.2.0"'
app "$work/clash-app" Tr.Mid four '"Tr.Mid" = { path = "../mid" }
"Tr.Other" = { path = "../other" }'
if "$lyric_bin" build --manifest "$work/clash-app/lyric.toml" --target native >"$work/clash.log" 2>&1; then
  fail "two versions of Tr.Lib were accepted" "$work/clash.log"
fi
grep -q "error\[B0076\]: 'Tr.Lib' is depended on at both" "$work/clash.log" || fail "the clash was refused for another reason" "$work/clash.log"
printf '"Tr.Lib" = "0.2.0"\n' >> "$work/clash-app/lyric.toml"
run_app "$work/clash-app" 4 "the program's own declaration choosing the version"

echo "native-satellite-transitive-e2e: OK"
