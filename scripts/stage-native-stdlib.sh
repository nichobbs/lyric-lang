#!/usr/bin/env bash
# stage-native-stdlib.sh: build the prebuilt native standard library a release ships (docs/76 section 7).
#
# Writes <lib-dir>/native-std/<triple>/ (libLyric.Stdlib.a, its ThinLTO twin, and a .lyri and .native.toml per
# package) with the given compiler, which finds the stdlib sources as a native build does.
#
# Usage: stage-native-stdlib.sh <lyric-binary> <lib-dir> [triple|all]
#   all: one set per supported triple, which is what a release archive carries (Q-NP-006).
set -euo pipefail

LYRIC_BIN="${1:?usage: stage-native-stdlib.sh <lyric-binary> <lib-dir> [triple|all]}"
LIB_DIR="${2:?usage: stage-native-stdlib.sh <lyric-binary> <lib-dir> [triple|all]}"
triple="${3:-}"

stage() { # triple ("" = host)
  local args=(--internal-native-stdlib "$LIB_DIR/native-std")
  if [ -n "$1" ]; then
    args+=(--triple "$1")
  fi
  "$LYRIC_BIN" "${args[@]}"
}

if [ "$triple" != all ]; then
  stage "$triple"
  exit 0
fi

# The macOS triples name the oldest release each set's objects link on without a warning.
for t in x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu arm64-apple-macosx11.0.0 x86_64-apple-macosx10.15.0 \
  x86_64-pc-windows-msvc; do
  stage "$t"
done

# Apple clang has no WebAssembly backend; Homebrew's LLVM does.  Pinned to the LLVM of the pinned wasi-sdk (34,
# fetch-wasm-toolchain.sh), whose linker must read this set's `--lto` bitcode (B0078).
# Captured first: `grep -q` closing a pipe early would fail it under pipefail.
targets="$(clang --print-targets)"
if grep -q wasm32 <<<"$targets"; then
  stage wasm32-wasip1
else
  command -v brew >/dev/null || { echo "::error::clang has no wasm32 backend and there is no Homebrew to get one"; exit 1; }
  brew list llvm@23 >/dev/null 2>&1 || brew install llvm@23
  PATH="$(brew --prefix llvm@23)/bin:$PATH" stage wasm32-wasip1
fi
