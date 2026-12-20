# JVM TIR lowers `newListWithCapacity` and `List.clear` (D1052)

docs/70 phase 4b part 6, #8613. Two collection registry gaps of the bundled standard library (the `Std.Collections` map views, about 80 call sites) lower from TIR on the JVM. Covered by `scripts/ci/jvm-via-tir/listcap.l`.
