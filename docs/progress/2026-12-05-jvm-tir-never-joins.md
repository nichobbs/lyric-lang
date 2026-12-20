# JVM TIR ends `Never`-typed joins as unreachable (D1117)

docs/70 phase 4b part 7, #8613. An `if`, `match` or block of type `Never` ends as unreachable, fixing a `VerifyError` in functions whose `match` returns in every arm through a `try` (found by the JVM self-test batch with `LYRIC_JVM_VIA_TIR=1`). Covered by `scripts/ci/jvm-via-tir/nevertry.l`.
