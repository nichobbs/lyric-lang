# JVM TIR lowers `Byte` arithmetic (D1102)

docs/70 phase 4b part 7, #8613. `Byte` `+ - * / %`, the comparisons, compound assignment to a local or field and `toString` lower from TIR on the unsigned value, with the overflow panic of D163. Covered by `scripts/ci/jvm-via-tir/bytes.l`.
