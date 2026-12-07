# D1203: the MSIL TIR lowering lowers the unsigned conversions, unsigned range patterns and the operators of distinct types (docs/70 phase 4c, part 11, slice 1)

**Status:** accepted; implemented. Extends D1201 (unsigned values as signed slots) and D1200 (distinct and range subtypes).

## Context

Part 10 left four groups on the AST path: the checked and corrected `ULong` conversions of D278 (the MSIL bridge did not run `Tir.Unsigned`, so `toLong`, `toDouble` and `toFloat` on a `ULong` reached the lowering as built-ins it refused); `UInt.toLong`/`toDouble`/`toFloat` and `Byte.toLong`; range patterns over `UInt` and `ULong` (a signed comparison is wrong past the sign bit); and the operators on distinct and range subtypes (`Cents + Cents`, `UserId == UserId`), their compound assignments and their `toString`/`println`, about 40 functions in the corpus.

## Decision

- **`Tir.Unsigned` runs in the MSIL bridge**, between `?` propagation and loop invariants, as in the JVM and native bridges. Its blocks read the bits through `CvReinterpret`, which lowers as the identity: `UInt` and `ULong` already are the signed slot of the same width (D1201).
- **Zero-extension.** `UInt.toLong` is `conv.u8`, `UInt.toDouble` and `toFloat` are `conv.u8` then `conv.r8`/`conv.r4`; a `Byte` widens to `Long` with `conv.u8` and to `Int` as it is; `toString` of a `Byte` renders its `int32` as an `Int`.
- **Unsigned range patterns** compare with `clt.un` and `cgt.un` and branch on the result; a `Byte` range and literal pattern use the plain comparison (its slot is zero-extended).
- **Distinct and range operators** act on the underlying value, as the AST lowering does: each operand is the new expression `CvUnwrapDistinct(sym)` of the operand, typed as the underlying scalar (`TirDistinct.isUnsigned` selects `UInt`/`ULong`), so every existing arithmetic, comparison, `toString` and `println` path applies; an arithmetic result is wrapped again through the type's static `from`, which re-checks a range (`range_subtype_arith_self_test`). A compound assignment to a local or a field of such a type reads the `value` field, applies the operator and wraps through `from`.
- **`toLong` on a distinct type over `ULong`** reads the 64-bit pattern (`HighHalf.from(2^64-1).toLong()` is `-1`, pinned by `unsigned_literal_max_self_test`), as the AST lowering has it: `Tir.Unsigned` leaves a `ULong.toLong` whose receiver is the unwrap of a distinct type as the builtin, which the MSIL lowering emits as the identity; only a plain `ULong` takes D278's checked block.
- A `for` over a range of `UInt` or `ULong` stays refused: the checker gives it no type (I0002), so no program reaches the lowering.

## Verification

`msil-via-tir-e2e.sh` with the fixtures `unsigned_checked`, `unsigned_ranges` and `distinct_ops` (both builds print the same output and every function lowers from TIR); the census of `unsigned_widen_self_test`, `unsigned_typed_ops_self_test`, `distinct_ops_self_test` and `range_subtype_arith_self_test`.
