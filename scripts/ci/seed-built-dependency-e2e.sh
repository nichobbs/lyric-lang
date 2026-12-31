#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# seed-built-dependency-e2e.sh — a current consumer of a library the stage-0
# seed built (#10332, D1565).
#
# A library is consumed only when its package interface has the required format
# (`Lyric.RestoredPackages.requiredInterfaceFormat`, 16):
#
#   - a seed that writes it: a field default that is not a literal
#     (`= newList()`) is taken from the seed's interface;
#   - an older seed: the build of the consumer fails with I0014, naming the
#     format the seed wrote.
#
# The seed is `.bootstrap/stage0/lyric`, acquired with `bootstrap.sh --stage 0`
# when it is not there.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/seed-built-dependency-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bin/lyric}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
seed="$REPO_ROOT/.bootstrap/stage0/lyric"
if [ ! -x "$seed" ]; then
  (cd "$REPO_ROOT" && ./scripts/bootstrap.sh --stage 0)
fi
[ -x "$seed" ] || { echo "::error::no stage-0 seed at $seed"; exit 1; }
[ -x "$lyric_bin" ] || { echo "::error::lyric not found at $lyric_bin"; exit 1; }
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

manifest() { # dir name [dependency]
  mkdir -p "$1/src"
  cat > "$1/lyric.toml" <<EOF2
[package]
name = "$2"
version = "0.1.0"

[project]
name = "$2"
output_assembly = "bin/$2.dll"

[project.packages]
"$2" = "src"
EOF2
  if [ -n "${3:-}" ]; then
    printf '\n[dependencies]\n"%s" = { path = "../%s" }\n' "$3" "$3" >> "$1/lyric.toml"
  fi
}

manifest "$work/SeedLib" SeedLib
cat > "$work/SeedLib/src/lib.l" <<'EOF2'
package SeedLib
import Std.Collections

pub record R {
  pub n: Int
  pub xs: List[Int] = newList()
}
EOF2
manifest "$work/SeedApp" SeedApp SeedLib
cat > "$work/SeedApp/src/main.l" <<'EOF2'
package SeedApp
import Std.Core
import Std.Collections
import SeedLib

func main(): Unit {
  val r = R(n = 1)
  println(toString(r.xs.count))
}
EOF2
"$seed" build --manifest "$work/SeedLib/lyric.toml" >/dev/null
lib="$(find "$work/SeedLib/bin" -name SeedLib.dll | head -1)"
format="$("$seed" interface dump "$lib" | sed -n '1s/.*(format \([0-9]*\)).*/\1/p')"
[ -n "$format" ] || { echo "::error::no interface format in the seed's dump of $lib"; exit 1; }
if [ "$format" -ge 16 ]; then
  "$lyric_bin" build --manifest "$work/SeedApp/lyric.toml" >/dev/null
  app="$(find "$work/SeedApp/bin" -name SeedApp.dll | head -1)"
  out="$(cd "$(dirname "$app")" && dotnet SeedApp.dll)"
  [ "$out" = "0" ] || { echo "::error::seed-built default: expected 0, got '$out'"; exit 1; }
  echo "seed-built dependency: the non-literal default is taken (format $format)"
else
  if "$lyric_bin" build --manifest "$work/SeedApp/lyric.toml" >"$work/app.log" 2>&1; then
    echo "::error::a library with interface format $format was consumed"
    exit 1
  fi
  grep -q "I0014.*interface format $format, need 16" "$work/app.log" ||
    { echo "::error::expected I0014 naming format $format:"; cat "$work/app.log"; exit 1; }
  echo "seed-built dependency: a format-$format library is refused with I0014"
fi
echo "seed-built dependency e2e: ok"
