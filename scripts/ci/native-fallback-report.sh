#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-fallback-report.sh - run a native CI script with the TIR census on and
# report every function that stayed on the AST path (docs/70 phase 4a, D898).
#
# `native-via-tir-census.sh` covers a chosen set of programs. The graphics,
# window, text, game and UI jobs build programs it never sees, so each of those
# jobs runs its scripts through this wrapper: `LYRIC_NATIVE_VIA_TIR=1` makes every
# native build print its census, and the wrapper ends with the distinct
# "fallback:" reasons and their counts (also written to the job summary).
#
# Strict by default (D909): a fallback is an error, the gate that precedes making
# the TIR lowering unconditional (docs/70 section 13, phase 4a).
# `LYRIC_TIR_FALLBACK_STRICT=0` reports without failing, for investigating a new
# fallback.  `String.normalize` is a deliberate native refusal (docs/01) and is
# the only reason that is never counted.
#
# Usage: [LYRIC_TIR_FALLBACK_STRICT=0] bash scripts/ci/native-fallback-report.sh <script> [args...]
# ---------------------------------------------------------------------------
set -uo pipefail

if [ $# -eq 0 ]; then
  echo "usage: native-fallback-report.sh <script> [args...]" >&2
  exit 2
fi

log="$(mktemp "${TMPDIR:-/tmp}/native-fallback.XXXXXX")"
trap 'rm -f "$log"' EXIT

LYRIC_NATIVE_VIA_TIR=1 bash "$@" 2>&1 | tee "$log"
status=${PIPESTATUS[0]}

# A symbol id is per build, so it is dropped before counting.
report="$(grep -E '^  fallback: ' "$log" | grep -v 'builtin String.normalize' \
  | sed -E 's/#-?[0-9]+/#N/g; s/ x [0-9]+$//' | sort | uniq -c | sort -rn || true)"

echo "=== native TIR fallbacks: $1 ==="
if [ -z "$report" ]; then
  echo "none"
else
  echo "$report"
fi

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "### native TIR fallbacks: \`$1\`"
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
if [ -n "$report" ] && [ "${LYRIC_TIR_FALLBACK_STRICT:-1}" = "1" ]; then
  echo "::error::$1 has functions on the AST path (strict mode, D909; set LYRIC_TIR_FALLBACK_STRICT=0 to report without failing)"
  exit 1
fi
