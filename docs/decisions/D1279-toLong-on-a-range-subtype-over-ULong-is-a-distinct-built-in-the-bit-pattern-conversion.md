# D1279: `toLong()` called on a range subtype or distinct type over `ULong` is its own built-in, `ULong.toLongBits` (docs/70 phase 3c part 13)

**Status:** accepted; implemented. Extends D278 (`Tir.Unsigned`) and the D1257-era JVM census follow-up from the JVM via-TIR session.

## Context

On the AST path `h.toLong()` where `h` is a range subtype or distinct type over `ULong` keeps the 64-bit pattern (`HighHalf.from(18446744073709551615u64).toLong()` is `-1`, `unsigned_literal_max_self_test`), while `h.value.toLong()` (the explicit unwrap, a plain `ULong`) is checked and panics `ULong value is above Long.MaxValue and does not fit in a Long`. The builder gave both the same TIR, `ULong.toLong` over `XConvert(CvUnwrapDistinct, h)`. `Tir.Unsigned` told the two apart by looking at the receiver (an unwrap node means bit pattern), which also made the explicit `.value` form a bit pattern: a divergence from the AST path that no backend could repair.

## Decision

1. The builder (`buildUnderlyingConversion`) emits `ULong.toLongBits` for `toLong()` called directly on a refined or distinct receiver whose underlying type is `ULong` and whose result is `Long`. Every other `toLong()` on a `ULong`, including the one on an explicit `.value`, stays `ULong.toLong`.
2. `Tir.Unsigned` rewrites `ULong.toLongBits` to the plain `ULong.toLong` built-in, which the backends already read as the 64-bit reinterpretation, and lowers every `ULong.toLong` it finds to the checked block (D278), whatever its receiver. The backends are unchanged: after the pass no `ULong.toLong` is checked and none is a bit pattern by accident.

## Verification

`tir_build_self_test.l` (the range subtype's method builds one `ULong.toLongBits`, a plain `ULong` none) and `tir_unsigned_self_test.l` (the method on a range subtype leaves one `ULong.toLong` and no panic; on `.value` it is the checked block with one panic).
