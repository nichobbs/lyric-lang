#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# unsigned-spec-aliased-import-e2e.sh — a generic of another package that uses
# an aliased import and a selective rename, specialised with UInt and ULong,
# re-checks in its own scope (#8020): no spurious M0007.
#
#   LYRIC_BIN=<lyric> bash scripts/ci/unsigned-spec-aliased-import-e2e.sh [target...]
#
# Three layouts: one project (source), and the generic's package built to a
# restored DLL (dotnet).  Default targets: dotnet jvm.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; cannot run unsigned-spec aliased-import e2e" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/src" "$work/util/src" "$work/gen/src" "$work/app/src"

cat > "$work/util.l" <<'LYR'
package Util

pub func twice[T](x: in T): T { x }
pub func bump(x: in Int): Int { x + 1 }
LYR
cat > "$work/gen.l" <<'LYR'
package Gen

import Std.Core
import Util as U
import Util.{bump as inc}

pub func pass[T](x: in T): T {
  val n = U.bump(1) + inc(2)
  if n > 100 { return x }
  U.twice(x)
}
LYR
cat > "$work/main.l" <<'LYR'
package App

import Std.Core
import Gen

func main(): Int {
  val a: UInt = 7u32
  val b: ULong = 9u64
  println(toString(pass(a)))
  println(toString(pass(b)))
  0
}
LYR

cp "$work/util.l" "$work/src/util.l"; cp "$work/gen.l" "$work/src/gen.l"; cp "$work/main.l" "$work/src/main.l"
cat > "$work/lyric.toml" <<'TOML'
[package]
name = "UnsignedSpec"
version = "0.1.0"
[project]
name = "UnsignedSpec"
output = "single"
output_assembly = "unsignedspec.dll"
[project.packages]
"App" = "src/main.l"
"Gen" = "src/gen.l"
"Util" = "src/util.l"
TOML

targets=("$@")
if [[ ${#targets[@]} -eq 0 ]]; then
  targets=(dotnet jvm)
fi
fail=0
for target in "${targets[@]}"; do
  got="$("$lyric_bin" run --manifest "$work/lyric.toml" --target "$target" 2>&1 | grep -E '^(7|9)$' || true)"
  if [[ "$got" != $'7\n9' ]]; then
    echo "::error::unsigned specialisation with aliased imports on --target $target printed:" >&2
    printf '%s\n' "$got" >&2
    "$lyric_bin" run --manifest "$work/lyric.toml" --target "$target" >&2 || true
    fail=1
  else
    echo "PASS: unsigned specialisation, aliased imports, source project on $target"
  fi
done

# The generic's package and its import built to restored DLLs (dotnet).
cp "$work/util.l" "$work/util/src/util.l"; cp "$work/gen.l" "$work/gen/src/gen.l"; cp "$work/main.l" "$work/app/src/main.l"
cat > "$work/util/lyric.toml" <<'TOML'
[package]
name = "ut"
version = "0.1.0"
[project]
name = "Util"
output_assembly = "Util.dll"
[project.packages]
"Util" = "src"
TOML
cat > "$work/gen/lyric.toml" <<'TOML'
[package]
name = "gn"
version = "0.1.0"
[project]
name = "Gen"
output_assembly = "Gen.dll"
[project.packages]
"Gen" = "src"
[dependencies]
ut = { path = "../util" }
TOML
cat > "$work/app/lyric.toml" <<'TOML'
[package]
name = "ap"
version = "0.1.0"
[project]
name = "App"
output = "single"
[project.packages]
"App" = "src"
[dependencies]
gn = { path = "../gen" }
TOML
"$lyric_bin" build --manifest "$work/util/lyric.toml" > "$work/util.log" 2>&1 || { cat "$work/util.log" >&2; fail=1; }
"$lyric_bin" build --manifest "$work/gen/lyric.toml" > "$work/gen.log" 2>&1 || { cat "$work/gen.log" >&2; fail=1; }
got="$("$lyric_bin" run --manifest "$work/app/lyric.toml" --target dotnet 2>&1 | grep -E '^(7|9)$' || true)"
if [[ "$got" != $'7\n9' ]]; then
  echo "::error::unsigned specialisation of a restored generic with aliased imports printed:" >&2
  printf '%s\n' "$got" >&2
  "$lyric_bin" run --manifest "$work/app/lyric.toml" --target dotnet >&2 || true
  fail=1
else
  echo "PASS: unsigned specialisation, aliased imports, restored DLLs on dotnet"
fi
exit $fail
