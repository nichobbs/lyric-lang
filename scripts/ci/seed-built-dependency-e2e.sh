#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# seed-built-dependency-e2e.sh — a current consumer of libraries the stage-0
# seed built (#10332, D1567).
#
#   - A field default that is not a literal (`= newList()`) is taken from the
#     seed's interface.
#   - A format-7 field default that calls an async function is not taken (format
#     7 does not say whether it is a generator): the call that omits it is I0017.
#     A parameter's default is a thunk the seed compiled, so it is not affected.
#
# The seed is `.bootstrap/stage0/lyric`, acquired with `bootstrap.sh --stage 0`
# when it is not there.  The second case is about format 7 alone; once the seed
# writes a later format it does not arise, and D1565 slice 5 removes the script.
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
"$lyric_bin" build --manifest "$work/SeedApp/lyric.toml" >/dev/null
app="$(find "$work/SeedApp/bin" -name SeedApp.dll | head -1)"
out="$(cd "$(dirname "$app")" && dotnet SeedApp.dll)"
[ "$out" = "0" ] || { echo "::error::seed-built default: expected 0, got '$out'"; exit 1; }
echo "seed-built dependency: the non-literal default is taken"

manifest "$work/GenLib" GenLib
cat > "$work/GenLib/src/lib.l" <<'EOF2'
package GenLib

pub async func gen(): Int {
  yield 1
}

pub record Q {
  pub x: Int = gen()
}
EOF2
manifest "$work/GenApp" GenApp GenLib
cat > "$work/GenApp/src/main.l" <<'EOF2'
package GenApp
import Std.Core
import GenLib

func main(): Unit {
  println(toString(Q().x))
}
EOF2
"$seed" build --manifest "$work/GenLib/lyric.toml" >/dev/null
lib="$(find "$work/GenLib/bin" -name GenLib.dll | head -1)"
format="$("$seed" interface dump "$lib" | head -1)"
case "$format" in
  *"(format 7)"*)
    if "$lyric_bin" build --manifest "$work/GenApp/lyric.toml" >"$work/gen.log" 2>&1; then
      echo "::error::a construction omitting a format-7 field default that names an async function compiled"
      exit 1
    fi
    grep -q 'I0017' "$work/gen.log" || { echo "::error::expected I0017:"; cat "$work/gen.log"; exit 1; }
    echo "seed-built dependency: the default naming an async function is I0017"
    ;;
  *)
    echo "seed-built dependency: the seed writes $format, so no format-7 default arises"
    ;;
esac
echo "seed-built dependency e2e: ok"
