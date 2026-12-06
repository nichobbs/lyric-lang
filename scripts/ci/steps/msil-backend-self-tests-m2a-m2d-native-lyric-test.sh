#!/usr/bin/env bash
# Moved verbatim from the ci.yml step "MSIL backend self-tests M2a-M2d (native lyric test)" (it ran under `bash -e`).
set -e
set -euo pipefail
if [ ! -d .bootstrap/stage1 ] || [ ! -f .bootstrap/stage1/Lyric.Lyric.Cli.dll ]; then
  echo "::error::stage 1 bundle missing; skipping MSIL backend self-tests"
  exit 1
fi
lyric_bin="bootstrap/src/Lyric.Cli.Aot/bin/${BUILD_CONFIG}/lyric"
if [ ! -x "$lyric_bin" ]; then
  echo "::error::AOT binary not found at $lyric_bin; skipping MSIL backend self-tests"
  exit 1
fi
ran=""
for t in \
  lyric-compiler/msil/msil_self_test_m2a.l \
  lyric-compiler/msil/msil_self_test_m2b.l \
  lyric-compiler/msil/msil_self_test_m2c.l \
  lyric-compiler/msil/msil_self_test_m2d.l \
  lyric-compiler/msil/msil_self_test_m88.l \
  lyric-compiler/msil/msil_bracket_arg_self_test.l \
  lyric-compiler/msil/msil_operand_guard_self_test.l \
  lyric-compiler/msil/msil_bare_enum_case_guard_self_test.l \
  lyric-compiler/msil/lowering_token_self_test.l \
  lyric-compiler/msil/metadata_reader_self_test.l ; do
  echo "=== $t ==="
  bash scripts/ci-retry-on-signal.sh "$lyric_bin" test --target dotnet "$t"
  ran="$ran $t"
done
# Param-row and value-type-audit oracle (#7445): a program, not a @test_module.
LYRIC_LOAD_COMPILER=1 bash scripts/ci-retry-on-signal.sh "$lyric_bin" run lyric-stdlib/tests/metadata_reader_tests.l
echo "MSIL backend self-tests ran:$ran" >> "$GITHUB_STEP_SUMMARY"
