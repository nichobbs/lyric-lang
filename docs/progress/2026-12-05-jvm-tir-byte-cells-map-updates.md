# JVM TIR lowers a `Byte` in a cell, map updates and type tests (D1128)

docs/70 phase 4b part 9, #8613. A `Byte` captured by a closure, `m[k] op= v` on a `Map`, `case p is T` and `Std.Environment.args()` lower from TIR on the JVM. Covered by `scripts/ci/jvm-via-tir/morelower.l`.
