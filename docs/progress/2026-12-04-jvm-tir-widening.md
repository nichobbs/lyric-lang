# JVM TIR lowers `Byte` and `UInt` widenings (D1088)

docs/70 phase 4b part 7, #8613. `Byte` to `Int`/`UInt` and `UInt` to `ULong` lower from TIR (the last zero-extended). Covered by `scripts/ci/jvm-via-tir/widen.l`.
