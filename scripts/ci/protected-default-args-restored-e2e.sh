#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# protected-default-args-restored-e2e.sh — a protected entry and a protected
# function with defaulted parameters, called with the argument omitted from
# another package (#8100): on dotnet the dependency is a restored DLL and the
# default is read from its exported default thunk; on the JVM it is source.
#
#   LYRIC_BIN=<lyric> bash scripts/ci/protected-default-args-restored-e2e.sh [target...]
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; cannot run protected default-args e2e" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/dep/src" "$work/app/src"
cat > "$work/dep/lyric.toml" <<'TOML'
[package]
name = "pd"
version = "0.1.0"
[project]
name = "PDep"
output_assembly = "PDep.dll"
[project.packages]
"PDep" = "src"
TOML
cat > "$work/dep/src/p.l" <<'LYR'
package PDep

import Std.Core

pub protected type Counter {
  var n: Int = 0

  pub entry add(by: in Int = 1): Int {
    n = n + by
    n
  }

  pub func get(scale: in Int = 10): Int { n * scale }
}
LYR
cat > "$work/app/lyric.toml" <<'TOML'
[package]
name = "pa"
version = "0.1.0"
[project]
name = "PApp"
output = "single"
[project.packages]
"PApp" = "src"
[dependencies]
pd = { path = "../dep" }
TOML
cat > "$work/app/src/a.l" <<'LYR'
package PApp

import Std.Core
import PDep

func main(): Int {
  val c = Counter()
  println(toString(c.add()))
  println(toString(c.add(by = 5)))
  println(toString(c.get()))
  println(toString(c.get(scale = 2)))
  0
}
LYR

"$lyric_bin" build --manifest "$work/dep/lyric.toml" > "$work/dep.log" 2>&1 || { cat "$work/dep.log" >&2; exit 1; }
targets=("$@")
if [[ ${#targets[@]} -eq 0 ]]; then
  targets=(dotnet jvm)
fi
fail=0
for target in "${targets[@]}"; do
  got="$("$lyric_bin" run --manifest "$work/app/lyric.toml" --target "$target" 2>&1 | grep -E '^[0-9]+$' || true)"
  if [[ "$got" != $'1\n6\n60\n12' ]]; then
    echo "::error::protected default arguments on --target $target printed:" >&2
    printf '%s\n' "$got" >&2
    "$lyric_bin" run --manifest "$work/app/lyric.toml" --target "$target" >&2 || true
    fail=1
  else
    echo "PASS: protected default arguments omitted across packages on $target"
  fi
done
exit $fail
