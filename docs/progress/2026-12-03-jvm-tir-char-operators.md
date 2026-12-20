# JVM TIR lowers `String + Char`, the `Char` narrowings and `T.default` (D1056)

docs/70 phase 4b part 6, #8613. Found by the JVM self-test sweep with the switch on (39 files, 432 tests): `String + Char` (39 functions), `Int.toChar` and `T.default` (41) were among the remaining reasons. Covered by `scripts/ci/jvm-via-tir/charops.l`.
