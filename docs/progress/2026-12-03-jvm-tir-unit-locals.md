# JVM TIR lowers `Unit` locals (D1055)

docs/70 phase 4b part 6, #8613. A `Unit` `val` or `var` lowers from TIR on the JVM with no slot. Covered by `scripts/ci/jvm-via-tir/unitlocals.l`.
