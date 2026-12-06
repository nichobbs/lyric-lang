#!/usr/bin/env bash
# Moved verbatim from the ci.yml step "Per-package compiler emit (#2592 self-hosted compiler DLLs)" (it ran under `bash -e`).
set -e
set -euo pipefail
lyric_bin="bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin"
  exit 1
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
st="lyric-compiler/lyric/typechecker_self_test.l"
"$lyric_bin" --internal-perpackage-build "$st" "$work/out"
for dll in Lyric.Lyric.Lexer.dll Lyric.Lyric.Parser.dll Lyric.Lyric.TypeChecker.dll; do
  if [ ! -f "$work/out/$dll" ]; then
    echo "::error::expected per-package compiler DLL missing: $dll"
    exit 1
  fi
done
# Bundle marker so findCompiledLibDir honours LYRIC_STDLIB_BIN (#3199).
cp .bootstrap/stage1/Lyric.Stdlib.dll "$work/out/"
rc=0
out="$(LYRIC_STDLIB_BIN="$work/out" "$lyric_bin" test "$st" --target dotnet 2>&1)" || rc=$?
printf '%s\n' "$out" | tail -20
if [ "$rc" -ne 0 ]; then
  echo "::error::typechecker self-test FAILED against per-package emit output (docs/43 naming gap re-opened, or LYRIC_STDLIB_BIN silently fell back to the F#-linked path)"
  exit 1
fi
echo "per-package compiler closure emits and runs correctly (docs/43 naming gap fixed, positive pass gate #3199)"
