# D1316: the MSIL TIR lowering covers more conversion methods, the bitwise methods of host enums, `toString` of host value types and the `object` parameters of `impl` methods (docs/70 phase 4c, part 17, slice 3)

**Status:** accepted; implemented. Extends D1315.

## Context

The CI census of the dotnet corpus (the three `msil-tir-census` artifacts of the main run of 2026-12-10) still named, beside the families D1315 lowered, single-construct gaps in the tests that pin those constructs: `Char.toLong`, `Char.toDouble`, `Char.toByte`, `Byte.toDouble`, `Byte.toFloat` and `Double.toByte` as builtins, `a.or(b)`/`shl` on a host enum (`hostEnum.*`), `toString` of a `Guid` or a `DateTime`, and the `impl` methods whose `Self` in a non-receiver position the AST lowering registers as `object` (`Solo6421.combine`, `Box6417.dup`).

## Decision

- `Char.toLong`, `Char.toDouble`, `Byte.toDouble` and `Byte.toFloat` are `conv.i8`, `conv.r8` and `conv.r4` of the zero-extended value, `Char.toByte` is `conv.u1`, and `Double.toByte` and `Float.toByte` truncate to `Int` first and then wrap modulo 256 (`conv.u1` straight from a float is unspecified outside 0..255 and saturates from .NET 11): the AST lowering's `toByte`.
- `hostEnum.and`, `or`, `xor`, `shl` and `shr` are the bitwise instructions on the enum's underlying integer, as the `Int` methods are.
- A host value type renders through `Object.ToString()` of its box in `toString`, except `DateTime`, whose ISO-8601 round-trip form (`ToString("o")`, #2184) is the AST lowering's own path and stays on it.
- A class passed to the `object` parameter the AST lowering registers for an `impl` method's `Self` (D1315's reference widening, applied to classes) needs no instruction, a class result of an `object` callee is narrowed with a `castclass`, and the callee narrows such a parameter in its prologue.

## Verification

`scripts/ci/msil-via-tir/conv_misc.l`, 9 of 9 functions from TIR, identical on both paths. `impl_method_self_test.l` goes from 38 of 51 to 25 of 27 functions lowered in its own census (the remaining one is `inout self` typed `object` by reference).
