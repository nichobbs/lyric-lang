# D1355: the MSIL TIR lowering lowers the monad accessors, `hashCode`, `Nat` and the builtins of a slice of records (docs/70 phase 4c part 18)

**Status:** accepted; implemented. Extends D1103, D1133, D1244 and the JVM's D1306.

## Problem

The census of the compiler's self-tests (the `msil-tir-census` artifacts) and of the corpus names builtins that kept a function on the AST path: `Result.value`, `Result.error` and `Option.value`, `hashCode`, `Char.toFloat`, `Int.toNat` and `Nat.toInt` (a `Nat` had no MSIL type, so a parameter, result or operator on one fell back too), and `append` and `toList` of a slice of records or other classes (held as a `List<object>` behind a `T[]`-typed signature, so the scalar-array code of `lowerSliceBuiltin` did not apply).

## Decision

- `r.value`, `r.error` and `o.value` are lowered by the code generator's own accessor (`lowerBuiltinMonadAccessorMsil`, reached through `TirLowerEnv.monadAccessor`): the receiver is cast to the case class and the payload read through the closed instantiation, as on the AST path; a receiver of the other case is an `InvalidCastException`, the contract guards the access with `isOk` or `isSome`. `CvLongToNat` (a `Long` taken as a `Nat`) is the checked `.toNat()`. The payload type must be the node's type.
- `hashCode(x)` is `Object.GetHashCode()` of the value, boxed when it is a scalar (`TirTokens.objGetHashCode`).
- `Char.toFloat` and the conversions of a `Nat` (`toInt`, `toLong`, `toDouble`, `toFloat`) are the plain conversion opcodes. A `Nat` is an `int64` (`msilTyOf`), operated on as a `Long`: the AST lowering checks the invariant at the conversions that make one, not at the operators (`3 - 4` is `-1`). `Byte`, `Char`, `Int`, `Long`, `Double` and `Float` `.toNat()` is the checked widening of `emitCheckedToNatMsil`: a negative `Int` or `Long`, or a `Double` that truncates below zero (NaN included), throws `OverflowException` with the AST path's message.
- `append` and `toList` of a slice of classes build a fresh `List<object>` (or `List<T>` for `toList`) from the elements read through `IList`; `append` adds the new element last.

## Verification

`scripts/ci/msil-via-tir/builtins_monad_nat.l` (22 of 22 from TIR, `Count.from(8i64)` over a `Nat`-backed distinct type included; output identical to the AST build, including `3 - 4` as a `Nat` and the checked `toNat` of a negative `Int`).
