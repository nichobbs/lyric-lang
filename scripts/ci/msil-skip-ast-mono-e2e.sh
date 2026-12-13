#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# msil-skip-ast-mono-e2e.sh - strict MSIL builds, which skip the AST
# monomorphiser (docs/70 phase 4c part 19, D1382, D1383).
#
# A strict package (`LYRIC_MSIL_TIR_STRICT=1`, or one of the toolchain's own
# packages by default) does not run the AST monomorphiser: every function is
# lowered from the typed IR and `Tir.Mono` makes the instances.  This script
# builds every `lyric-*` manifest in strict mode and requires each that builds
# without strict mode (the AST fallback allowed, `LYRIC_MSIL_TIR_STRICT=0`) to
# build in it, then runs the project and restored-package e2e scripts in strict
# mode.  A manifest that does not build in either mode (a native-only library)
# is not covered.
#
# Usage: bash scripts/ci/msil-skip-ast-mono-e2e.sh [path/to/lyric]
# ---------------------------------------------------------------------------
set -uo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo"
lyric_bin="${1:-${LYRIC_BIN:-./bin/lyric}}"
out="$(mktemp -d "${TMPDIR:-/tmp}/msil-skip-ast-mono.XXXXXX")"
trap 'rm -rf "$out"' EXIT

build() { # build <manifest> <strict 0|1> <outfile>
  env -u LYRIC_MSIL_TIR_CENSUS_FILE LYRIC_MSIL_VIA_TIR=1 LYRIC_MSIL_TIR_STRICT="$2" \
    "$lyric_bin" build --manifest "$1" -o "$3" --target dotnet --no-restore > "$3.log" 2>&1
}

failed=0
built=0
for m in lyric-*/lyric.toml; do
  d="$(dirname "$m")"
  if build "$m" 1 "$out/$d.strict.dll"; then
    built=$((built + 1))
    continue
  fi
  if ! build "$m" 0 "$out/$d.base.dll"; then
    echo "skip-ast-mono: $d does not build without strict mode either (not covered)"
    continue
  fi
  echo "::error::$d builds without strict mode but not with it"
  grep -E "error" "$out/$d.strict.dll.log" | head -5
  tail -3 "$out/$d.strict.dll.log"
  failed=1
done
echo "skip-ast-mono: $built manifest(s) build in strict mode"

for s in msil-via-tir-project-e2e msil-via-tir-restored-e2e; do
  # The e2e scripts read the census a build prints on stderr; the CI job sends it to a file (LYRIC_MSIL_TIR_CENSUS_FILE) instead.
  if ! env -u LYRIC_MSIL_TIR_CENSUS_FILE LYRIC_MSIL_TIR_STRICT=1 LYRIC_BIN="$lyric_bin" bash "scripts/ci/$s.sh"; then
    echo "::error::$s fails in strict mode"
    failed=1
  fi
done
exit $failed
