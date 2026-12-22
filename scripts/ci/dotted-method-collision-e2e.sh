#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# dotted-method-collision-e2e.sh: a record method and a dot-named function of
# one name and one signature (docs/01: a method call binds the body method, a
# call through the type names the dot-named function) each keep their own
# default, in the declaring package and in an application that restores the
# built library.  Both were recorded under one DefPath key, so the interface
# held one default for the two (D1563).
#
#   bash scripts/ci/dotted-method-collision-e2e.sh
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
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/lib/src" "$work/app/src"

cat > "$work/lib/lyric.toml" <<'TOML'
[package]
name = "Dm.Lib"
version = "0.1.0"
[project]
name = "Dm.Lib"
output = "single"
output_assembly = "DmLib.dll"
[project.packages]
"DmLib" = "src/lib.l"
TOML
cat > "$work/lib/src/lib.l" <<'EOF'
package DmLib

pub record Acc {
  n: Int

  func scaled(self: in Acc, k: in Int = 7): Int = self.n - k

  func pick[T](self: in Acc, a: in T, b: in T): T = a
}

pub func Acc.scaled(self: in Acc, k: in Int = 3): Int = self.n + k

pub func Acc.pick[T](self: in Acc, a: in T, b: in T): T = b

pub func inPackage(a: in Acc): String =
  toString(a.scaled()) + " " + toString(Acc.scaled(a))
EOF
cat > "$work/app/lyric.toml" <<'TOML'
[package]
name = "Dm.App"
version = "0.1.0"
[project]
name = "Dm.App"
output = "single"
output_assembly = "DmApp.dll"
[project.packages]
"DmApp" = "src/app.l"
[dependencies]
"Dm.Lib" = { path = "../lib" }
TOML
cat > "$work/app/src/app.l" <<'EOF'
package DmApp

import DmLib

func main(): Int {
  val a = Acc(n = 10)
  println(inPackage(a))
  println(toString(a.scaled()) + " " + toString(Acc.scaled(a)))
  println(toString(a.pick(1, 2)) + " " + toString(Acc.pick(a, 1, 2)))
  0
}
EOF

fail=0
if ! "$lyric_bin" build --manifest "$work/lib/lyric.toml" >"$work/lib.log" 2>&1; then
  echo "FAIL: the library did not build"; cat "$work/lib.log"; exit 1
fi
out="$("$lyric_bin" run --manifest "$work/app/lyric.toml" 2>&1)"
if [ "$(echo "$out" | tail -3 | tr '\n' ' ')" != "3 13 3 13 1 2 " ]; then
  echo "FAIL: expected '3 13' twice and then '1 2', got:"; echo "$out"; fail=1
fi

[ "$fail" -eq 0 ] && echo "record method beside a dot-named function: ok"
exit "$fail"
