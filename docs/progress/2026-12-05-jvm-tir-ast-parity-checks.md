# JVM TIR makes the checks the AST lowering makes (D1128)

docs/70 phase 4b part 9, #8613. The twelve `--target jvm` self-test files that failed or hung only with `LYRIC_JVM_VIA_TIR=1` (slice bounds, the surrogate check of `s[i]`, a host array passed back to the host, float range patterns, compound assignment order, the process argv, a `try` in an operand, the exit of a `scope` by a panic) pass with it on, and a fixture per cause is in `scripts/ci/jvm-via-tir-e2e.sh`.
