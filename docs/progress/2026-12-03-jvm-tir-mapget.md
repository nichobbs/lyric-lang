# JVM TIR lowers `mapGet` (D1082)

docs/70 phase 4b part 6, #8613. A call of `Std.Collections.mapGet` lowers from TIR on the JVM as the AST lowering's intrinsic. Found by the sweep (a "function the code generator does not know" for each instance). Covered by `scripts/ci/jvm-via-tir/xgeneric.l`.
