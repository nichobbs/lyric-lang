#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# template-restored-e2e.sh: the aspect, config and wire templates of a library
# restored from a registry (#10306).  The library is published to a local feed
# and the application restores it by version, so it reaches the templates only
# through the package interface (docs/70 format 15):
#   - an aspect template, instantiated with `from` and woven around a function
#     of the application, with its config overridden;
#   - a config template;
#   - a wire template, included and exposed.
#
#   bash scripts/ci/template-restored-e2e.sh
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
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export NUGET_PACKAGES="$work/nuget"
mkdir -p "$work/lib/src" "$work/app/src" "$work/feed"

cat > "$work/lib/lyric.toml" <<'TOML'
[package]
name = "Tmpl.Lib"
version = "1.0.0"
[project]
name = "Tmpl.Lib"
output_assembly = "Tmpl.Lib.dll"
[project.packages]
"Tmpl.Lib" = "src/lib.l"
TOML
cat > "$work/lib/src/lib.l" <<'EOF'
package Tmpl.Lib

import Std.Core

pub aspect Noisy {
  config {
    label: String = "lib"
  }
  around(call) -> ret {
    println("before " + config.label)
    ret = call.proceed()
    println("after " + config.label)
  }
}

pub config Server {
  port: Int = 8080
}

pub wire Greeting {
  @provided name: String
  singleton greeting: String = "hello " + name
  expose greeting
}
EOF
cat > "$work/app/lyric.toml" <<'TOML'
[package]
name = "Tmpl.App"
version = "1.0.0"
[project]
name = "Tmpl.App"
output_assembly = "Tmpl.App.dll"
[project.packages]
"Tmpl.App" = "src/app.l"
[dependencies]
"Tmpl.Lib" = "1.0.0"
TOML
cat > "$work/app/src/app.l" <<'EOF'
package Tmpl.App

import Tmpl.Lib

func two(): Int {
  2
}

aspect N from Tmpl.Lib.Noisy {
  matches: name like "two"
  config {
    label: String = "app"
  }
}

config Main from Tmpl.Lib.Server {
}

wire App {
  @provided who: String
  include Tmpl.Lib.Greeting as G {
    @provided name: who
  }
  singleton said: String = G.greeting
  expose said
}

func main() {
  println(toString(two()))
  println(toString(Main.port))
  App.bootstrap("there")
  println(App.said())
}
EOF
printf '<?xml version="1.0"?><configuration><packageSources><clear/><add key="local" value="%s"/></packageSources></configuration>' \
  "$work/feed" > "$work/app/nuget.config"

fail() { echo "FAIL: $1"; [ -n "${2:-}" ] && cat "$2"; exit 1; }
"$lyric_bin" build --manifest "$work/lib/lyric.toml" >"$work/lib.log" 2>&1 || fail "the library did not build" "$work/lib.log"
"$lyric_bin" publish --manifest "$work/lib/lyric.toml" --registry "$work/feed" --api-key local -o "$work/nupkg" >"$work/pub.log" 2>&1 ||
  fail "the library was not published" "$work/pub.log"
"$lyric_bin" restore --manifest "$work/app/lyric.toml" >"$work/restore.log" 2>&1 || fail "restore failed" "$work/restore.log"
out="$("$lyric_bin" run --manifest "$work/app/lyric.toml" 2>&1)"
want="before app after app 2 8080 hello there "
if [ "$(echo "$out" | tail -5 | tr '\n' ' ')" != "$want" ]; then
  echo "FAIL: restored templates: expected '$want', got:"; echo "$out"; exit 1
fi
echo "templates of a restored library: ok"
