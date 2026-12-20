# JVM TIR lowers tuples, nullable descriptors, `implies` and `??` (D1053)

docs/70 phase 4b part 6, #8613. Tuple values and patterns, `T?` in descriptors, `implies` and `??` lower from TIR on the JVM; `newList` of a bracketed element type is recognised. Covered by `scripts/ci/jvm-via-tir/tuples.l`.
