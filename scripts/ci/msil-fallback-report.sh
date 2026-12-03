#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# msil-fallback-report.sh - run a dotnet CI script with the TIR census on and report
# every function that stayed on the AST path (docs/70 phase 4c, D961).
#
# `LYRIC_MSIL_VIA_TIR=1` makes every `--target dotnet` build print its census
# (`msil via-TIR: N of M functions lowered from TIR` and one `  fallback: <reason>
# x <count>` line per reason); the wrapper ends with the distinct reasons and
# their counts (also written to the job summary).  It is the inventory that gates
# making the TIR lowering the default and then deleting the MSIL AST lowering.
#
# Report-only by default: the inventory is not empty yet.
# `LYRIC_TIR_FALLBACK_STRICT=1` fails the run when any function stayed on the AST
# path (the switch D909 turned on for native once its inventory was empty).
#
# Usage: [LYRIC_TIR_FALLBACK_STRICT=1] bash scripts/ci/msil-fallback-report.sh <script> [args...]
# ---------------------------------------------------------------------------
set -uo pipefail

if [ $# -eq 0 ]; then
  echo "usage: msil-fallback-report.sh <script> [args...]" >&2
  exit 2
fi

log="$(mktemp "${TMPDIR:-/tmp}/msil-fallback.XXXXXX")"
trap 'rm -f "$log"' EXIT

LYRIC_MSIL_VIA_TIR=1 bash "$@" 2>&1 | tee "$log"
status=${PIPESTATUS[0]}

# A symbol id is per build, so it is dropped before counting.
report="$(grep -E '^  fallback: ' "$log" \
  | sed -E 's/#-?[0-9]+/#N/g; s/ x [0-9]+$//' | sort | uniq -c | sort -rn || true)"
lowered="$(grep -E '^msil via-TIR: ' "$log" \
  | sed -E 's/^msil via-TIR: ([0-9]+) of ([0-9]+) .*/\1 \2/' \
  | awk '{a += $1; b += $2} END {print a + 0 " of " b + 0}')"

echo "=== MSIL TIR fallbacks: $1 (functions lowered from TIR: $lowered) ==="
if [ -z "$report" ]; then
  echo "none"
else
  echo "$report"
fi

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### MSIL TIR fallbacks: $1 (functions lowered from TIR: $lowered)"
    if [ -z "$report" ]; then echo "none"; else echo '```'; echo "$report"; echo '```'; fi
  } >> "$GITHUB_STEP_SUMMARY"
fi

if [ "${LYRIC_TIR_FALLBACK_STRICT:-}" = "1" ] && [ -n "$report" ]; then
  echo "::error::a function stayed on the AST path (strict mode)"
  exit 1
fi
exit "$status"
