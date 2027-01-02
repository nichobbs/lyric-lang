#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# seed-built-dependency-e2e.sh — a current consumer of a library the stage-0
# seed built (#10332, D1565).
#
# A `.NET` library is consumed only when its package interface has the required
# format (`Lyric.RestoredPackages.requiredDotnetInterfaceFormat`, 22, D1696):
#
#   - built by the current compiler: a field default that is not a literal
#     (`= newList()`) is taken from the library's interface;
#   - built by a seed that writes the required format: the same;
#   - built by an older seed: the build of the consumer fails with I0014, naming
#     the format the seed wrote.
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
# Builds the consumer against the library as built, runs it, and checks the default taken from the interface.
consume() { # who built the library
  "$lyric_bin" build --manifest "$work/SeedApp/lyric.toml" >/dev/null
  local app out
  app="$(find "$work/SeedApp/bin" -name SeedApp.dll | head -1)"
  out="$(cd "$(dirname "$app")" && dotnet SeedApp.dll)"
  [ "$out" = "0" ] || { echo "::error::$1-built default: expected 0, got '$out'"; exit 1; }
  echo "$1-built dependency: the non-literal default is taken"
}

interface_format() { # compiler assembly
  "$1" interface dump "$2" | sed -n '1s/.*(format \([0-9]*\)).*/\1/p'
}

"$lyric_bin" build --manifest "$work/SeedLib/lyric.toml" >/dev/null
consume current

rm -rf "$work/SeedLib/bin" "$work/SeedApp/bin"
"$seed" build --manifest "$work/SeedLib/lyric.toml" >/dev/null
lib="$(find "$work/SeedLib/bin" -name SeedLib.dll | head -1)"
format="$(interface_format "$seed" "$lib")"
[ -n "$format" ] || { echo "::error::no interface format in the seed's dump of $lib"; exit 1; }
if [ "$format" -ge 22 ]; then
  consume seed
else
  if "$lyric_bin" build --manifest "$work/SeedApp/lyric.toml" >"$work/app.log" 2>&1; then
    echo "::error::a library with interface format $format was consumed"
    exit 1
  fi
  grep -q "I0014.*interface format $format, need 22" "$work/app.log" ||
    { echo "::error::expected I0014 naming format $format:"; cat "$work/app.log"; exit 1; }
  echo "seed-built dependency: a format-$format library is refused with I0014"
fi
echo "seed-built dependency e2e: ok"
