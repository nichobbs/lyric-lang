# JVM TIR passes array elements and arrays by reference (D1084)

docs/70 phase 4b part 7, #8613. `a[i]` as an `out` or `inout` argument is a place class over the array and the index, and an `out` or `inout` parameter (or cell) of an `array[N, T]` type is a `Lyric$Ref$L` narrowed to the array descriptor. Covered by `scripts/ci/jvm-via-tir/arrayrefs.l`: 10 of 10 functions lowered from TIR.

The same part adds the array index check to the lowering (D1085), `__lyricKeyEq` for host `==`, the array-typed unerase cast, and fallbacks for a generic record's array field and a `.copy` over an array field; the generics self-test batch passes with the switch on (2877 of 3969 user functions lowered).

Compound assignment to a field, a typed-array element and a `String` lowers from TIR (D1086), covered by `scripts/ci/jvm-via-tir/compound.l`.
