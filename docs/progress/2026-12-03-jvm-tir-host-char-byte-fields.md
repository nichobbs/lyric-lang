# JVM TIR lowers host `Char` and `Byte` values and public host fields (D1051)

docs/70 phase 4b part 6, #8613. Host calls whose arguments or results are `Char` or `Byte` values, and reads of public host fields (JDK constants such as `Integer.MAX_VALUE`, and instance fields), lower from TIR on the JVM, with the boundary checks the AST path applies. Covered by `scripts/ci/jvm-via-tir/hostmembers.l`.
