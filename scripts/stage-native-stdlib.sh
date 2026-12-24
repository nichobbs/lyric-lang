#!/usr/bin/env bash
# stage-native-stdlib.sh: build the prebuilt native standard library a release ships (docs/76 section 7).
#
# Writes <lib-dir>/native-std/<triple>/ (libLyric.Stdlib.a, its ThinLTO twin, and a .lyri and .native.toml per
# package) with the given compiler, which finds the stdlib sources as a native build does.
#
# Usage: stage-native-stdlib.sh <lyric-binary> <lib-dir> [triple]
set -euo pipefail

LYRIC_BIN="${1:?usage: stage-native-stdlib.sh <lyric-binary> <lib-dir> [triple]}"
LIB_DIR="${2:?usage: stage-native-stdlib.sh <lyric-binary> <lib-dir> [triple]}"
triple="${3:-}"

args=(--internal-native-stdlib "$LIB_DIR/native-std")
if [ -n "$triple" ]; then
  args+=(--triple "$triple")
fi
"$LYRIC_BIN" "${args[@]}"
