# The JVM TIR fallback census over all JVM CI (D1122)

`LYRIC_JVM_TIR_CENSUS_FILE`, `scripts/ci/jvm-fallback-census.sh`, the `jvm-tir-census` action and `scripts/ci/run-ci-job-steps.py` with `scripts/ci/jvm-census-diff.sh` give the inventory D930 asks for before the default flip: every `--target jvm` build of the three `compiler-self-tests-jvm` jobs runs through the TIR path and reports the functions that stayed on the AST path, by reason and family, as a job summary and an artifact. The table of the first run is below; the regressions the on/off diff found are fixed (`Float` ranges, `Std.Environment.args()`, `slice(start, end)` checks, `s[i]` on a surrogate half, a `try` expression behind another operand through the hoisting pass).

CENSUS_TABLE_PLACEHOLDER
