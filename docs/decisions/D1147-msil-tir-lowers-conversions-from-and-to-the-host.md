# D1147: `CvFromHost` and `CvBoxToHost` are lowered from TIR on dotnet (docs/70 phase 4c, part 8, slice 4)

**Status:** accepted; implemented. Extends D1134.

## Context

The builder converts a host value used where the language has its own type with `CvFromHost` (a host `byte[]` as a `slice[Byte]`, a host `Task<T>` as the built-in `Task[T]`, a host `Object` as the type the checker wants) and a Lyric value passed where the host wants its own with `CvBoxToHost`. The lowering counted every one ("a conversion: CvFromHost", 26 functions, "CvBoxToHost" 9).

## Decision

A host array of a scalar or `String` element has the MSIL type of the slice of that element (`T[]`, the same CLR array: the AST lowering passes a host array and a slice through unchanged). `CvFromHost` lowers its operand and then does nothing when the two types lower alike, unboxes or casts when the operand is the host's `Object`, and fails with both types otherwise. `CvBoxToHost` does nothing when the types lower alike and boxes a value type passed as the host's `Object`.

## Verification

`scripts/ci/msil-via-tir/hostconv.l` passes `Encoding.UTF8.GetBytes(s)` (a host `byte[]`) through as a `slice[Byte]` and gives a `slice[Byte]` to `Convert.ToBase64String`; output identical to the AST build, every function lowered from TIR.
