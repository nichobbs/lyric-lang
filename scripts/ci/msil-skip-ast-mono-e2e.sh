#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# msil-skip-ast-mono-e2e.sh - the MSIL build with the AST monomorphiser skipped
# for strict packages (docs/70 phase 4c part 19, D1382).
#
# `LYRIC_MSIL_SKIP_AST_MONO=1` is an interim, opt-in switch (default off; it is
# not a user-facing option and goes away when the skip becomes the default for
# strict packages, tracked on #8613).  This script is what keeps the path
# tested until then:
#   1. every `lyric-*` manifest that builds without the switch builds with it
#      (strict mode on), except the manifests named in KNOWN_BLOCKED, each of
#      which is a prerequisite of making the switch the default (D1382);
#   2. the project and restored-package e2e scripts pass with it on.
#
# Usage: bash scripts/ci/msil-skip-ast-mono-e2e.sh [path/to/lyric]
# ---------------------------------------------------------------------------
set -uo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo"
lyric_bin="${1:-${LYRIC_BIN:-./bin/lyric}}"
out="$(mktemp -d "${TMPDIR:-/tmp}/msil-skip-ast-mono.XXXXXX")"
trap 'rm -rf "$out"' EXIT

# D1382: still AST-lowered shapes that need the AST copies: the members of an `impl` of an interface with contracts (lyric-testing) and a
# generic called from the `entry` of a protected type with fields, which the typed IR does not lower yet (lyric-ui).
KNOWN_BLOCKED=" lyric-testing lyric-ui "

build() { # build <manifest> <switch 0|1> <outfile>
  env -u LYRIC_MSIL_TIR_CENSUS_FILE LYRIC_MSIL_VIA_TIR=1 LYRIC_MSIL_TIR_STRICT=1 LYRIC_MSIL_SKIP_AST_MONO="$2" \
    "$lyric_bin" build --manifest "$1" -o "$3" --target dotnet --no-restore > "$3.log" 2>&1
}

failed=0
built=0
for m in lyric-*/lyric.toml; do
  d="$(dirname "$m")"
  if build "$m" 1 "$out/$d.skip.dll"; then
    built=$((built + 1))
    continue
  fi
  if ! build "$m" 0 "$out/$d.base.dll"; then
    echo "skip-ast-mono: $d does not build without the switch either (not covered)"
    continue
  fi
  if [[ "$KNOWN_BLOCKED" == *" $d "* ]]; then
    echo "skip-ast-mono: $d is a known blocker (D1382)"
    continue
  fi
  echo "::error::$d builds without LYRIC_MSIL_SKIP_AST_MONO but not with it"
  grep -E "error" "$out/$d.skip.dll.log" | head -5
  failed=1
done
echo "skip-ast-mono: $built manifest(s) build with the switch"

for s in msil-via-tir-project-e2e msil-via-tir-restored-e2e; do
  # The e2e scripts read the census a build prints on stderr; the CI job sends it to a file (LYRIC_MSIL_TIR_CENSUS_FILE) instead.
  if ! env -u LYRIC_MSIL_TIR_CENSUS_FILE LYRIC_MSIL_SKIP_AST_MONO=1 LYRIC_BIN="$lyric_bin" bash "scripts/ci/$s.sh"; then
    echo "::error::$s fails with LYRIC_MSIL_SKIP_AST_MONO=1"
    failed=1
  fi
done
exit $failed
