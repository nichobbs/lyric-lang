#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# built-against-e2e.sh - a restored package built against another public surface of a dependency warns W0044 (#10307).
#
# `a` is built against `b`; the app restores both.  Unchanged, or with only a body of `b` changed and `b` rebuilt, the app
# builds without a warning.  With a declaration added to `b` (any surface change), the app warns, naming both packages.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/built-against-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d "${TMPDIR:-/tmp}/built-against.XXXXXX")"
trap 'rm -rf "$work"' EXIT

package() {
  local dir="$1" name="$2" deps="$3"
  mkdir -p "$work/$dir/src"
  cat > "$work/$dir/lyric.toml" <<TOML
[package]
name = "$name"
version = "1.0.0"

[project]
name = "$name"
output = "single"
output_assembly = "$name.dll"

[project.packages]
"$name" = "src/lib.l"
$deps
TOML
}

library_b() {
  cat > "$work/b/src/lib.l" <<LYRIC
package BaLib

pub func twice(x: in Int): Int = $1
$2
LYRIC
}

package b BaLib ""
library_b "x * 2" ""
package a BaMid '
[dependencies]
BaLib = { path = "../b" }'
cat > "$work/a/src/lib.l" <<'LYRIC'
package BaMid

import BaLib

pub func quad(x: in Int): Int = BaLib.twice(BaLib.twice(x))
LYRIC
package app BaApp '
[dependencies]
BaMid = { path = "../a" }
BaLib = { path = "../b" }'
cat > "$work/app/src/lib.l" <<'LYRIC'
package BaApp

import BaMid

func main(): Unit {
  println(toString(BaMid.quad(2)))
}
LYRIC

build() { "$lyric_bin" build --manifest "$work/$1/lyric.toml" > "$work/$1.log" 2>&1 || { cat "$work/$1.log"; exit 1; }; }
expect_quiet() {
  build app
  if grep -q W0044 "$work/app.log"; then
    cat "$work/app.log"; echo "::error::$1: the app warned W0044"; exit 1
  fi
}

build b
build a
"$lyric_bin" interface dump "$work/a/bin/BaMid.dll" | grep -q "^built against (1)" || {
  echo "::error::BaMid records nothing it was built against"; exit 1; }
expect_quiet "unchanged"

library_b "x + x" ""
build b
expect_quiet "a body change"

library_b "x + x" "pub func thrice(x: in Int): Int = x * 3"
build b
build app
grep -q "warning\[W0044\]: package BaMid 1.0.0 was built against BaLib 1.0.0, but BaLib 1.0.0 with a different public interface is restored" "$work/app.log" || {
  cat "$work/app.log"; echo "::error::a changed surface did not warn W0044"; exit 1; }
[ "$(cd "$work/app" && dotnet exec bin/BaApp.dll)" = "8" ] || { echo "::error::the app does not run"; exit 1; }

echo "built-against e2e: ok"
