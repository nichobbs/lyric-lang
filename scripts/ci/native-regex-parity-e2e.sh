#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-regex-parity-e2e.sh: the native regex engine answers as .NET does (lyric-stdlib/tests/regex_parity.l).
#
#   LYRIC_BIN=<lyric> bash scripts/ci/native-regex-parity-e2e.sh
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
: "${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

"$LYRIC_BIN" run lyric-stdlib/tests/regex_parity.l | tr -d '\r' | grep -v '^built ' >"$work/dotnet.txt"
"$LYRIC_BIN" run --target native lyric-stdlib/tests/regex_parity.l | tr -d '\r' | grep -v '^built ' >"$work/native.txt"
lines="$(wc -l <"$work/dotnet.txt" | tr -d ' ')"
[ "$lines" -ge 1500 ] || { echo "native-regex-parity-e2e: FAILED: only $lines lines of output"; exit 1; }
if ! diff "$work/dotnet.txt" "$work/native.txt" >"$work/diff.txt"; then
  head -40 "$work/diff.txt"
  echo "native-regex-parity-e2e: FAILED: native differs from dotnet"
  exit 1
fi
echo "native-regex-parity-e2e: OK ($lines lines)"
