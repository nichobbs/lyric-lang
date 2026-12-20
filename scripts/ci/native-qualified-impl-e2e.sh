#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-qualified-impl-e2e.sh: a call from one package to a method of an
# `impl` whose interface the impl wrote qualified (`impl Qi.Iface.Consumer for
# Box`) lowers on `--target native` (#10222).  The method's DefPath key names the
# interface as written, the code generator's signature table by its bare name,
# so the call had no IR name (N0007).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/native-qualified-impl-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
work="$(mktemp -d "${TMPDIR:-/tmp}/qualified-impl.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/src"
cat > "$work/lyric.toml" <<'TOML'
[package]
name = "Qi.App"
version = "0.1.0"

[project]
name = "Qi.App"
output_assembly = "Qi.App.dll"

[project.packages]
"Qi.Iface" = "src/iface.l"
"Qi.Impl" = "src/impl.l"
"Qi.App" = "src/main.l"
TOML
cat > "$work/src/iface.l" <<'EOF2'
package Qi.Iface

pub interface Consumer {
  func consume(n: in Int, handler: (Int) -> Int): Int
  func close(): Unit
}
EOF2
cat > "$work/src/impl.l" <<'EOF2'
package Qi.Impl

import Qi.Iface

pub record Box {
  base: Int
}

impl Qi.Iface.Consumer for Box {
  func consume(n: in Int, handler: (Int) -> Int): Int {
    handler(n + self.base)
  }
  func close(): Unit {
  }
}
EOF2
cat > "$work/src/main.l" <<'EOF2'
package Qi.App

import Std.Console
import Qi.Impl

func main(): Unit {
  val b = Box(base = 40)
  println(b.consume(2, { x -> x + 1 }).toString())
  b.close()
}
EOF2

"$lyric_bin" build --manifest "$work/lyric.toml" --target native -o "$work/qi" > "$work/build.log" 2>&1 || {
  cat "$work/build.log" >&2
  echo "FAIL: native build of a call to a qualified-interface impl method" >&2
  exit 1
}
out="$("$work/qi")"
if [ "$out" != "43" ]; then
  echo "FAIL: expected 43, got: $out" >&2
  exit 1
fi
echo "PASS: native, call to a qualified-interface impl method"
