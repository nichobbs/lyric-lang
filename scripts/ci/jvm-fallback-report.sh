#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# jvm-fallback-report.sh - run a JVM CI script with the TIR census on and report
# every function that stayed on the AST path (docs/70 phase 4b, D930, D943).
#
# `LYRIC_JVM_TIR_REPORT=1` makes every `--target jvm` build print its census
# (`jvm via-TIR: N of M functions lowered from TIR` and one `  fallback: <reason>
# x <count>` line per reason); the wrapper ends with the distinct reasons and
# their counts (also written to the job summary).  It is the inventory that
# gates making the TIR lowering the default (D859 is native's) and then deleting
# the JVM AST lowering.
#
# Report-only by default: the inventory is not empty yet.
# `LYRIC_TIR_FALLBACK_STRICT=1` fails the run when any function stayed on the AST
# path, which is the switch D909 turned on for native once its inventory was empty.
#
# Usage: [LYRIC_TIR_FALLBACK_STRICT=1] bash scripts/ci/jvm-fallback-report.sh <script> [args...]
# ---------------------------------------------------------------------------
set -uo pipefail

if [ $# -eq 0 ]; then
  echo "usage: jvm-fallback-report.sh <script> [args...]" >&2
  exit 2
fi

log="$(mktemp "${TMPDIR:-/tmp}/jvm-fallback.XXXXXX")"
trap 'rm -f "$log"' EXIT

LYRIC_JVM_TIR_REPORT=1 bash "$@" 2>&1 | tee "$log"
status=${PIPESTATUS[0]}

# A symbol id is per build, so it is dropped before counting.
report="$(grep -E '^  fallback: ' "$log" \
  | sed -E 's/#-?[0-9]+/#N/g; s/ x [0-9]+$//' | sort | uniq -c | sort -rn || true)"
lowered="$(grep -E '^jvm via-TIR: ' "$log" \
  | sed -E 's/^jvm via-TIR: ([0-9]+) of ([0-9]+) .*/\1 \2/' \
  | awk '{a += $1; b += $2} END {print a + 0 " of " b + 0}')"

echo "=== JVM TIR fallbacks: $1 (functions lowered from TIR: $lowered) ==="
if [ -z "$report" ]; then
  echo "none"
else
  echo "$report"
fi

# The bundled packages (the standard library and dependencies, lowered from their own TIR): the package is dropped so a
# reason counts once however many packages share it, and the counts are the packages' functions.
bundled_report="$(grep -E '^  bundled fallback: ' "$log" \
  | sed -E 's/^  bundled fallback: [^:]+: //; s/#-?[0-9]+/#N/g; s/ x [0-9]+$//' | sort | uniq -c | sort -rn || true)"
bundled_lowered="$(grep -E '^jvm via-TIR bundled ' "$log" \
  | sed -E 's/^jvm via-TIR bundled [^:]+: ([0-9]+) of ([0-9]+) .*/\1 \2/' \
  | awk '{a += $1; b += $2} END {print a + 0 " of " b + 0}')"
echo "=== JVM TIR fallbacks, bundled packages: $1 (functions lowered from TIR: $bundled_lowered) ==="
if [ -z "$bundled_report" ]; then
  echo "none"
else
  echo "$bundled_report"
fi

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### JVM TIR fallbacks: \`$1\` ($lowered lowered from TIR)"
    if [ -z "$report" ]; then
      echo "none"
    else
      echo '```'
      echo "$report"
      echo '```'
    fi
  } >> "$GITHUB_STEP_SUMMARY"
fi

if [ "$status" -ne 0 ]; then
  exit "$status"
fi
if { [ -n "$report" ] || [ -n "$bundled_report" ]; } && [ "${LYRIC_TIR_FALLBACK_STRICT:-0}" = "1" ]; then
  echo "::error::$1 has functions on the AST path (strict mode; unset LYRIC_TIR_FALLBACK_STRICT to report without failing)"
  exit 1
fi
