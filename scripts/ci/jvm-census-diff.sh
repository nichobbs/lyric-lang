#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# jvm-census-diff.sh - compare the per-step results of two runs of
# scripts/ci/run-ci-job-steps.py (the TIR switch on and off) and list the steps
# whose exit status differs (docs/70 phase 4b, D1122).  A step that passes with the
# switch off and fails with it on is a regression of the TIR lowering that the
# fixtures missed; the on-run's step log is <on-dir>/step.NNN.log.
#
# Usage: scripts/ci/jvm-census-diff.sh <on-dir> <off-dir>
# Exit 1 when some step fails with the switch on and passes with it off.
# ---------------------------------------------------------------------------
set -uo pipefail
on="${1:?usage: jvm-census-diff.sh <on-dir> <off-dir>}"
off="${2:?usage: jvm-census-diff.sh <on-dir> <off-dir>}"
bad=0
for r in "$on"/result.*; do
  n="${r##*.}"
  [ -f "$off/result.$n" ] || { echo "step $n: no baseline result"; continue; }
  a="$(cut -f1 "$r")"
  b="$(cut -f1 "$off/result.$n")"
  if [ "$a" != "0" ] && [ "$b" = "0" ]; then
    echo "REGRESSION step $n: $(cut -f2 "$r") (on: exit $a, off: exit $b) log: $on/step.$n.log"
    bad=1
  elif [ "$a" = "0" ] && [ "$b" != "0" ]; then
    echo "fixed step $n: $(cut -f2 "$r")"
  fi
done
exit "$bad"
