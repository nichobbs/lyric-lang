#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-catch-type-e2e.sh: `--target native` refuses a `catch` of any type but Bug or Exception (N0041, D1584).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/native-catch-type-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

: "${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cat > "$work/other.l" <<'LYRIC'
package Np.CatchOther

func main(): Int {
  try {
    panic("x")
  } catch ArgumentException as e {
    return 1
  }
  0
}
LYRIC
if "$LYRIC_BIN" build --target native "$work/other.l" -o "$work/other" >"$work/log" 2>&1; then
  echo "native-catch-type-e2e: FAILED: the build succeeded"
  exit 1
fi
grep -q 'N0041' "$work/log" || { cat "$work/log"; echo "native-catch-type-e2e: FAILED: N0041 not reported"; exit 1; }
echo "native-catch-type-e2e: OK"
