# D1322: the `ULong.toLong` reinterpretation lowers from TIR on the JVM (docs/70 phase 4b part 16)

**Status:** accepted; implemented. Extends D1279 and D508.

## Problem

`toLong()` on a range or distinct type over `ULong` reads the 64-bit pattern (D1279): the builder names it `ULong.toLongBits` and `Lyric.Tir.Unsigned` leaves a plain `ULong.toLong` for the backends, while `toLong()` on a `ULong` itself becomes the checked block. The JVM's numeric-conversion table had no `ULong` receiver, so the left-over built-in was `builtin ULong.toLong(ULong): Long` and the function stayed on the AST path (`range_subtype_self_test`, `unsigned_literal_max_self_test`).

## Decision

`numericRecvJvm` knows `ULong` (a `long`), and `lowerNumericConversion` accepts only `toLong` on it: the value as it is. `toDouble` and `toFloat` of a `ULong` are lowered to their corrected blocks before the backend and never reach the table.

## Verification

`scripts/ci/jvm-via-tir/ulongbits.l`: 3 of 3 functions from TIR; `HighHalf.from(2^64-1).toLong()` is `-1` and a plain `ULong` converts as before. `range_subtype_self_test` and `unsigned_literal_max_self_test` lose their `ULong.toLong` fallback.
