#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# opaque-impl-jvm-e2e.sh — `impl Interface for <opaque type>` on the JVM (#9038):
# the opaque class implements the interface and dispatches through it.
#
#   LYRIC_BIN=<lyric> bash scripts/ci/opaque-impl-jvm-e2e.sh
#
# --target jvm only: the MSIL backend does not emit the impl's methods on an
# opaque type yet (tracked on #9038).
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
BUILD_CONFIG="${BUILD_CONFIG:-Debug}"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric}"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; cannot run opaque-impl e2e" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cat > "$work/opaque_impl.l" <<'LYR'
@test_module
package OpaqueImpl

import Std.Core
import Std.Testing

pub interface Named {
  func name(): String
  func twice(n: in Int): Int
}

pub opaque type Hidden {
  label: String
}

func labelOf(h: in Hidden): String {
  h.label
}

impl Named for Hidden {
  func name(): String {
    labelOf(self)
  }

  func twice(n: in Int): Int {
    n * 2
  }
}

test "an opaque type implements an interface" {
  val n: Named = Hidden(label = "x")
  assertTrue(n.name() == "x", "name")
  assertTrue(n.twice(4) == 8, "twice")
}

test "a call on the opaque type itself reaches the impl" {
  val h = Hidden(label = "y")
  assertTrue(h.name() == "y", "name on the concrete type")
}
LYR
out="$("$lyric_bin" test --target jvm "$work/opaque_impl.l" 2>&1)" || {
  printf '%s\n' "$out" >&2
  echo "::error::impl Interface for an opaque type failed on --target jvm" >&2
  exit 1
}
grep -q "^# fail  0" <<< "$out" || { printf '%s\n' "$out" >&2; echo "::error::opaque impl tests failed" >&2; exit 1; }
echo "PASS: impl Interface for an opaque type on jvm"
