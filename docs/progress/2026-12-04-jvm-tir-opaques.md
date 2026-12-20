# JVM TIR lowers opaque types of the package (D1113)

docs/70 phase 4b part 7, #8613. A construction of an opaque type of the lowered package and a read of its fields (through the `$name()` accessors) lower from TIR. Covered by `scripts/ci/jvm-via-tir/opaques.l`.
