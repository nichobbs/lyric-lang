#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# msil-via-tir-census.sh - every ecosystem library built for dotnet with the TIR
# lowering on (docs/70 phase 4c, D1108).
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
# Usage: LYRIC_BIN=<lyric> bash scripts/ci/msil-via-tir-census.sh [lyric-*/lyric.toml ...]
# ---------------------------------------------------------------------------
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
lyric_bin="${LYRIC_BIN:-./bin/lyric}"
log="$(mktemp "${TMPDIR:-/tmp}/msil-via-tir-census.XXXXXX")"
trap 'rm -f "$log"' EXIT

if [ $# -gt 0 ]; then
  manifests=("$@")
else
  manifests=(lyric-*/lyric.toml)
fi

regressions=0
for m in "${manifests[@]}"; do
  echo "=== $m (via TIR) ==="
  if LYRIC_MSIL_VIA_TIR=1 "$lyric_bin" build --manifest "$m" --target dotnet > "$log" 2>&1; then
    grep -E '^msil via-TIR: |^  fallback: ' "$log"
  else
    grep -E '^msil via-TIR: |^  fallback: ' "$log"
    if LYRIC_MSIL_VIA_TIR=0 "$lyric_bin" build --manifest "$m" --target dotnet > /dev/null 2>&1; then
      tail -20 "$log"
      echo "::error::$m builds with --no-via-tir and fails with the TIR lowering on"
      regressions=$((regressions + 1))
    else
      echo "skipped: $m does not build for dotnet"
    fi
  fi
done

if [ "$regressions" -gt 0 ]; then
  echo "::error::$regressions library build(s) fail only with the TIR lowering on"
  exit 1
fi
