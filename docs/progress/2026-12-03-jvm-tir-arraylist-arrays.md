# JVM TIR lowers `array[N, T]` of a non-primitive element (D1083)

docs/70 phase 4b part 6, #8613. An array of a `String`, record or other reference element is an `ArrayList` on the JVM (D167); its literal, element read and write, `length`, `for` and value copy (a shallow `XArrayCopy`, as native's `lyric_list_copy`) lower from TIR. Covered by `scripts/ci/jvm-via-tir/arrays.l`.
