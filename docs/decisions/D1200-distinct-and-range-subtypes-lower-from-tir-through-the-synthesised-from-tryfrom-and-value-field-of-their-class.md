# D1200: distinct and range subtypes lower from TIR through the synthesised `from`, `tryFrom` and `value` field of their class (docs/70 phase 4c, part 10, slice 6)

**Status:** accepted; implemented. Extends D1119 (distinct types of other packages as classes) and D961.

## Context

The AST lowering makes a distinct or range subtype a sealed class wrapping one `value` field (`lowerMDistinctType`) with a static `from(x)` (a range subtype's bounds check throws there), a static `tryFrom(x)` returning `Result[Self, String]` (only when `Std.Core.Result` is imported) and a `toX` projection. The TIR names the same operations as `CvWrapDistinct`, `CvUnwrapDistinct` and `IoTryFrom`, and the MSIL lowering refused all three, so every function using `T.from`, `T.tryFrom` or an unwrap stayed on the AST path (about 15 functions of the dotnet corpus, `RangeSubtypeSelfTest`).

## Decision

`TirLowerEnv.distinct` (a closure behind `distinctResolverMsil`, as `hostTy` is, for the stage-0 seed, #9682) returns the layout the code generator registered for a class: the underlying MSIL type, the tokens of `from`, `tryFrom` and the `value` field, and the `Result[Self, String]` type of `tryFrom`. `CvWrapDistinct` calls `from` on the argument (required to have the underlying MSIL type), `CvUnwrapDistinct` reads the `value` field and `IoTryFrom` calls `tryFrom` when the argument and result types are the factory's; anything else falls back with its reason. The bounds check stays in the synthesised methods, so a range violation throws or returns `Err` with the AST lowering's own message.

## Verification

`msil-via-tir-e2e.sh` (`distinct`: 6 of 6 functions, identical output on both lowerings, the last call violating the range), `RangeSubtypeSelfTest` 31 of 65 functions lowered (the rest: `UInt`/`ULong`, `toString`/`println` of a distinct value, ranges over `Long` and `Double`) with 39 of 39 tests passing on both lowerings.
