#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# aspect-config-env.sh - an aspect's `config` is read from
# `LYRIC_ASPECT_<NAME>_<FIELD>` (docs/26 section 8, D1695).  A library template
# instantiated in another package: its required field stops startup when unset,
# the default (the instance's over the template's) applies, the environment
# overrides, and a value that does not parse stops startup with G0003.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/aspect-config-env.sh <target...>
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
lyric_bin="${LYRIC_BIN:-$REPO_ROOT/bin/lyric}"
# Each build runs from the scratch project, so a relative LYRIC_BIN must be resolved here.
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
work="$(mktemp -d "${TMPDIR:-/tmp}/aspect-config.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/lib" "$work/other" "$work/app"
cat > "$work/lyric.toml" <<'TOML'
[package]
name    = "Ac"
version = "0.1.0"

[project]
name = "Ac"

[project.packages]
"Lib" = "lib"
"Other" = "other"
"App" = "app"
TOML
cat > "$work/lib/lib.l" <<'LYRIC'
package Lib

import Std.Console

pub aspect Tagged {
  config {
    level: Int = 3
    enabled: Bool = true
    tag: String
  }
  matches: name like "work*"

  around(call) -> ret {
    println("level=" + toString(config.level) + " tag=" + config.tag + " enabled=" + toString(config.enabled))
    ret = call.proceed()
  }
}
LYRIC
# Another package with an aspect of the same name: each package reads its own block (and they share the variables).
cat > "$work/other/other.l" <<'LYRIC'
package Other

import Std.Console

aspect Mine {
  config {
    level: Int = 2
  }
  matches: name like "work*"

  around(args) -> ret {
    println("other level=" + toString(config.level))
    ret = proceed(args)
  }
}

pub func workOther(n: in Int): Int { n }
LYRIC
cat > "$work/app/app.l" <<'LYRIC'
package App

import Lib
import Other
import Std.Console

aspect Mine from Lib.Tagged {
  config { level: Int = 5 }
  matches: name like "work*"
}

func work(n: in Int): Int { n + 1 }

func main(): Unit {
  println(toString(work(1) + workSecond(1) + workOther(1)))
}
LYRIC
# A second file of the consumer package, wrapped by the same aspect: still one block.
cat > "$work/app/second.l" <<'LYRIC'
package App

func workSecond(n: in Int): Int { n }
LYRIC

fail=0
for t in "$@"; do
  run() { (cd "$work" && env "$@" "$lyric_bin" run --manifest lyric.toml --target "$t") 2>&1 || true; }
  # check <what> <expected line or regex> <env assignments...>
  check() {
    local what="$1" want="$2" out
    shift 2
    out="$(run "$@")"
    if grep -qE -- "$want" <<<"$out"; then
      echo "ok   aspect-config-env $what ($t)"
    else
      echo "FAIL aspect-config-env $what ($t): expected $want"; echo "$out" | tail -5; fail=1
    fi
  }
  check "required field unset" 'LYRIC_ASPECT_MINE_TAG\) is not set' -u LYRIC_ASPECT_MINE_TAG
  check "defaults" '^level=5 tag=t enabled=true$' LYRIC_ASPECT_MINE_TAG=t
  check "same name in another package" '^other level=2$' LYRIC_ASPECT_MINE_TAG=t
  check "override" '^level=8 tag=env enabled=false$' LYRIC_ASPECT_MINE_TAG=env LYRIC_ASPECT_MINE_LEVEL=8 LYRIC_ASPECT_MINE_ENABLED=false
  check "bad value" 'LYRIC_ASPECT_MINE_LEVEL.*G0003' LYRIC_ASPECT_MINE_TAG=t LYRIC_ASPECT_MINE_LEVEL=zz
done
exit $fail
