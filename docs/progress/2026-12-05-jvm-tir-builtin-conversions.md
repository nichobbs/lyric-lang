# JVM TIR lowers the numeric conversions and the slice and array conversions (D1129)

docs/70 phase 4b part 9, #8613. `Byte.toLong`, `Char.toInt`, `Long.toByte`, `UInt.toLong` and the other numeric conversion methods, the `Option[Int]` `indexOf` and `lastIndexOf` of `Std.String`, a slice's `.toArray()` and an array's `.toSlice()` lower from TIR on the JVM. Covered by `scripts/ci/jvm-via-tir/builtinconv.l`.
