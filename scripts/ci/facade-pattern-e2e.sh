#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# facade-pattern-e2e.sh — a union case pattern and the names read through a
# `pub use` facade alias: a value, a union case, a generic function and a
# method of a re-exported type (#9141).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/facade-pattern-e2e.sh [target...]
#
# Package `Lib` only re-exports `Lib.Client` (`pub use Lib.Client`) and the
# program does `import Lib as L`: `case L.Dot -> ...` must match the
# scrutinee's own union (not T0122), and a facade with no declarations of its
# own is a provided package (not T0215).  `L.Mark.Dash` and `L.Mark.Tally(n = 4)`
# name a case with its union through the facade (#10229).  Default targets: dotnet jvm; `native`
# runs from native-backend-self-tests.sh.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; cannot run facade-pattern e2e" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/src"
cat > "$work/lyric.toml" <<'TOML'
[package]
name = "FacadePattern"
version = "0.1.0"

[project]
name = "FacadePattern"
output = "single"
output_assembly = "fp.dll"

[project.packages]
"App" = "src/main.l"
"Lib" = "src/lib.l"
"Lib.Client" = "src/client.l"
TOML
cat > "$work/src/client.l" <<'LYR'
package Lib.Client

import Std.Core

pub val MAX: Int = 7

pub union Mark {
  case Dot
  case Dash
  case Tally(n: Int)
}

pub record Thing { pub n: Int }

pub func Thing.describe(self: in Thing): String { "thing" + toString(self.n) }

pub func ident[T](x: in T): T { x }
LYR
cat > "$work/src/lib.l" <<'LYR'
package Lib

pub use Lib.Client
LYR
cat > "$work/src/main.l" <<'LYR'
package App

import Std.Core
import Lib as L
import Lib.Client

func name(m: in L.Mark): String {
  match m {
    case L.Dot -> "dot"
    case L.Dash -> "dash"
    case _ -> "tally"
  }
}

func main(): Int {
  println(name(Dot))
  println(name(Dash))
  println(toString(L.MAX))
  println(name(L.Dot))
  println(name(L.Mark.Tally(n = 4)))
  println(name(L.Mark.Dash))
  println(toString(L.ident(3)))
  val t = L.Thing(n = 2)
  println(t.describe())
  0
}
LYR

targets=("$@")
if [[ ${#targets[@]} -eq 0 ]]; then
  targets=(dotnet jvm)
fi
fail=0
for target in "${targets[@]}"; do
  got="$("$lyric_bin" run --manifest "$work/lyric.toml" --target "$target" 2>&1 | grep -E '^(dot|dash|tally|7|3|thing2)$' || true)"
  want=$'dot\ndash\n7\ndot\ntally\ndash\n3\nthing2'
  if [[ "$got" != "$want" ]]; then
    echo "::error::facade pattern on --target $target printed:" >&2
    printf '%s\n' "$got" >&2
    "$lyric_bin" run --manifest "$work/lyric.toml" --target "$target" >&2 || true
    fail=1
  else
    echo "PASS: facade pattern on $target"
  fi
done
exit $fail
