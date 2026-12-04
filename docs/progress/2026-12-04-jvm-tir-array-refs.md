# JVM TIR passes array elements and arrays by reference (D1084)

docs/70 phase 4b part 7, #8613. `a[i]` as an `out` or `inout` argument is a place class over the array and the index, and an `out` or `inout` parameter (or cell) of an `array[N, T]` type is a `Lyric$Ref$L` narrowed to the array descriptor. Covered by `scripts/ci/jvm-via-tir/arrayrefs.l`: 10 of 10 functions lowered from TIR.
