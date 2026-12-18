#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# msil-via-tir-census.sh - every ecosystem library built for dotnet with the TIR
# lowering on (docs/70 phase 4c, D1118).
#
# `LYRIC_MSIL_VIA_TIR=1` makes each build lower the functions TIR covers from TIR
# and keep the rest on the AST path, printing `msil via-TIR: N of M functions
# lowered from TIR` and one `  fallback: <reason> x <count>` line per reason.  The
# e2e fixtures (`msil-via-tir-e2e.sh`) pin what is lowered and how; this walks the
# real libraries, whose functions the fixtures never see, so the reasons that
# remain are the inventory that gates making the TIR lowering the default (the
# fallback report, `msil-fallback-report.sh`, sums them).
#
# A library with no dotnet build (a native-only one) or one that fails to build
# for a reason of its own is named and skipped; a build that fails only with the
# switch on is the real finding, so each failure is rebuilt with it off and
# reported as a TIR regression when that build passes.
#
# With no arguments it also builds the closure stage 2 emits (the compiler, `Lyric.Cli`, and every public `Std.*` package of
# `lyric-stdlib/lyric.full.toml`, per package, as `bootstrap.sh` does) so the report shows everything the default flip needs
# (D1135); `LYRIC_CENSUS_SKIP_COMPILER=1` leaves that one out.
#
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/msil-via-tir-census.sh [lyric-*/lyric.toml ...]
# ---------------------------------------------------------------------------
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
log="$(mktemp "${TMPDIR:-/tmp}/msil-via-tir-census.XXXXXX")"
trap 'rm -f "$log"' EXIT

compiler=0
if [ $# -gt 0 ]; then
  manifests=("$@")
else
  manifests=(lyric-*/lyric.toml)
  [ "${LYRIC_CENSUS_SKIP_COMPILER:-}" = "1" ] || compiler=1
fi

regressions=0
for m in "${manifests[@]}"; do
  echo "=== $m (via TIR) ==="
  if LYRIC_MSIL_VIA_TIR=1 "$lyric_bin" build --manifest "$m" --target dotnet > "$log" 2>&1; then
    grep -E '^msil via-TIR: |^  fallback: ' "$log"
  else
    grep -E '^msil via-TIR: |^  fallback: ' "$log"
    # A library that does not build for dotnet for another reason (a native-only library: `nativeAddrOf`, C bindings, F0054/F0055) is no
    # regression of the lowering: only the typed IR's own refusal, I0004, is.
    if ! grep -q 'I0004' "$log"; then
      echo "skipped: $m does not build for dotnet (not a typed-IR refusal)"
    else
      tail -20 "$log"
      echo "::error::$m does not build with the typed-IR lowering"
      regressions=$((regressions + 1))
    fi
  fi
done

if [ "$compiler" = "1" ]; then
  # The closure `build_stage2` emits: the compiler (`Lyric.Cli`) and every public `Std.*` package of the full manifest, per
  # package, in one pass.
  echo "=== compiler and standard library packages (via TIR) ==="
  work="$(mktemp -d "${TMPDIR:-/tmp}/msil-via-tir-closure.XXXXXX")"
  {
    echo "package MsilViaTirClosureCensus"
    echo "import Lyric.Cli"
    echo "import Lyric.ContractMetaEmit"
    sed -n 's/^"\(Std\.[A-Za-z0-9.]*\)".*/\1/p' lyric-stdlib/lyric.full.toml | grep -v 'Host$' | while read -r pkg; do echo "import $pkg"; done
    echo "func main(): Unit { }"
  } > "$work/driver.l"
  mkdir -p "$work/out"
  if LYRIC_MSIL_VIA_TIR=1 "$lyric_bin" --internal-perpackage-build "$work/driver.l" "$work/out" --target dotnet > "$log" 2>&1; then
    grep -E '^msil via-TIR: |^  fallback: ' "$log"
  else
    grep -E '^msil via-TIR: |^  fallback: ' "$log"
    tail -20 "$log"
    echo "::error::the compiler and standard library closure fails to build with the TIR lowering on"
    regressions=$((regressions + 1))
  fi
  rm -rf "$work"
fi

if [ "$regressions" -gt 0 ]; then
  echo "::error::$regressions library build(s) fail only with the TIR lowering on"
  exit 1
fi
