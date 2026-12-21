#!/usr/bin/env bash
# `lyric prove` reports what a proof takes as given (D1536): the human line and
# the --json `assumptions` object, for a file that calls an @axiom function
# (twice, listed once), and the empty report for a file that calls none.
#
#   LYRIC_BIN=<lyric> bash scripts/ci/prove-assumptions.sh
set -euo pipefail
lyric_bin="${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
lyric_bin="$(cd "$(dirname "$lyric_bin")" && pwd)/$(basename "$lyric_bin")"
examples="$(cd "$(dirname "$0")/../.." && pwd)/examples/prove-assumptions"
out="$(mktemp)"
err="$(mktemp)"
trap 'rm -f "$out" "$err"' EXIT

fail() {
  echo "FAIL: $1"
  echo "--- stdout"; cat "$out"
  echo "--- stderr"; cat "$err"
  exit 1
}

run() {
  local rc=0
  "$@" > "$out" 2> "$err" || rc=$?
  echo "$rc"
}

# An axiom called twice by one function: proved, one line, one entry.
rc="$(run "$lyric_bin" prove "$examples/axiom/main.l")"
[ "$rc" -eq 0 ] || fail "axiom: expected the proof to go through"
grep -Eq "([0-9]+)/\1 obligations discharged" "$out" || fail "axiom: expected every obligation discharged"
grep -q 'taken as given without proof: 1 @axiom call(s), 0 unsafe block(s) and assume statement(s)' "$out" || fail "axiom: expected the taken-as-given line"
echo "PASS: axiom, human line"

rc="$(run "$lyric_bin" prove --json "$examples/axiom/main.l")"
[ "$rc" -eq 0 ] || fail "axiom --json: expected exit 0"
grep -q '"assumptions"' "$out" || fail "axiom --json: expected an assumptions object"
grep -q '"caller": "useTwice", "callee": "hostAbs"' "$out" || fail "axiom --json: expected the useTwice -> hostAbs pair"
[ "$(grep -c '"callee": "hostAbs"' "$out")" -eq 1 ] || fail "axiom --json: the pair must be listed once"
grep -q '"allowUnverified": false' "$out" || fail "axiom --json: expected allowUnverified false"
echo "PASS: axiom, --json assumptions"

# A file that calls no axiom: no line, empty lists.
rc="$(run "$lyric_bin" prove "$examples/none/main.l")"
[ "$rc" -eq 0 ] || fail "none: expected the proof to go through"
if grep -q 'taken as given' "$out"; then fail "none: no taken-as-given line expected"; fi
echo "PASS: none, no line"

rc="$(run "$lyric_bin" prove --json "$examples/none/main.l")"
[ "$rc" -eq 0 ] || fail "none --json: expected exit 0"
tr -d ' \n' < "$out" | grep -q '"axiomCalls":\[\],"assumes":\[\],"allowUnverified":false' || fail "none --json: expected empty assumption lists"
echo "PASS: none, --json empty lists"

# An unsafe block: its assertion is assumed (not an obligation), and the block
# is listed as a site the proof takes as given.
rc="$(run "$lyric_bin" prove "$examples/unsafe/main.l")"
[ "$rc" -eq 0 ] || fail "unsafe: expected the proof to go through"
grep -Eq "([0-9]+)/\1 obligations discharged" "$out" || fail "unsafe: expected every obligation discharged"
grep -q '0 @axiom call(s), 1 unsafe block(s) and assume statement(s)' "$out" || fail "unsafe: expected the unsafe block counted"
echo "PASS: unsafe, human line"

rc="$(run "$lyric_bin" prove --json "$examples/unsafe/main.l")"
[ "$rc" -eq 0 ] || fail "unsafe --json: expected exit 0"
tr -d ' \n' < "$out" | grep -q '"assumes":\[{"function":"trusted"' || fail "unsafe --json: expected the block listed under assumes"
echo "PASS: unsafe, --json assumes"
