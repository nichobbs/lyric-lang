#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# native-stdlib-all-triples-e2e.sh: a release's prebuilt standard library covers every supported triple (docs/76
# §7, Q-NP-006), cross-built by one host's compiler and clang.
#
#   LYRIC_BIN=<lyric> bash scripts/ci/native-stdlib-all-triples-e2e.sh
#
# Stages the sets as release-stage-native-stdlib.sh does and checks that each triple has both archives and a record
# and interface for the same packages.
# ---------------------------------------------------------------------------
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"
: "${LYRIC_BIN:?LYRIC_BIN must name the lyric binary}"
lyric_bin="$(cd "$(dirname "$LYRIC_BIN")" && pwd)/$(basename "$LYRIC_BIN")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/lib"
LYRIC_STD_PATH="$REPO_ROOT/lyric-stdlib/std" bash scripts/stage-native-stdlib.sh "$lyric_bin" "$work/lib" all

fail() {
  echo "native-stdlib-all-triples-e2e: FAILED: $1" >&2
  exit 1
}

# The directory names drop the vendor and OS version spellings (docs/76 §12.3).
for t in x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu arm64-apple-darwin x86_64-apple-darwin \
  x86_64-pc-windows-msvc wasm32-wasip1; do
  dir="$work/lib/native-std/$t"
  [ -s "$dir/libLyric.Stdlib.a" ] && [ -s "$dir/libLyric.Stdlib.lto.a" ] || fail "$t lacks an archive"
  # Sorted after the suffix is stripped: `ls` order depends on the suffix under a case-insensitive locale (macOS).
  packages="$(cd "$dir" && ls ./*.lyri | sed 's/\.lyri$//' | LC_ALL=C sort)"
  records="$(cd "$dir" && ls ./*.native.toml | sed 's/\.native\.toml$//' | LC_ALL=C sort)"
  [ "$packages" = "$records" ] || fail "$t has records and interfaces for different packages"
  [ "$(printf '%s\n' "$packages" | wc -l | tr -d ' ')" -ge 90 ] || fail "$t has only a few packages"
done
du -sh "$work/lib/native-std"
echo "native-stdlib-all-triples-e2e: OK"
