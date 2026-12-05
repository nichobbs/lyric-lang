# D976: A `slice[T]` of a scalar or `String` is a CLI array in the MSIL TIR lowering, and `Byte` is a value (docs/70 phase 4c, part 4, slice 2)

**Status:** accepted; implemented.

## Context

A `slice[T]` is an array or a `List`-backed slice at run time on the AST path (#2539): a bracket literal in a context that expects a slice is a genuine `T[]` (`newarr` plus `stelem`), but one met where no slice was expected, such as a literal in a tuple, is a `List<object>`, and a consumer narrows with `isinst` and copies (`emitObjectToSliceArrayMsil`). TIR has the checked type of every expression, so a `slice[T]` is statically known wherever the TIR lowering meets one.

## Decision

1. **A slice is its array.** `msilTyOf(slice[T])` is `T[]` (`MArray`) when `T` is `Int`, `Long`, `Double`, `Float`, `Bool`, `Char`, `Byte` or `String`: the same type the AST lowering gives a non-generic slice parameter, result, field or local, so the existing header and field checks (a type that differs from the AST lowering's falls back) keep a TIR-lowered function and an AST-lowered caller agreeing on the boundary. A slice of any other element type (a record, a union, a generic instance), whose AST representation is the erased `List<object>`, is not lowered and the function falls back. A literal where a slice is expected builds the array; an index read is `ldelem.<T>`; `length` is `ldlen` and `conv.i4`; `for` reads the array by index. A slice is never written through, so there is no store.
2. **`Byte` is a value.** `msilOfTy(Byte)` is `MByte`, so a `Byte` local, parameter, result, `List[Byte]` element and `slice[Byte]` element lower, a `Byte` literal is its `int32` value, and `Byte.toInt` is the value as it is (an unsigned `u1` is zero-extended on the stack) and `Byte.toLong` is `conv.i8`. Arithmetic, comparison and `toString` on a `Byte` are not lowered and fall back (the dual representations of `Byte` are docs/59's finding; they are separate follow-ups, not shipped as a guess).
3. **Not covered, counted as fallbacks:** `slice.append`, `slice.concat` and `slice.slice` (they allocate through helpers the AST lowering owns), a slice of a generic function's `T`, and an `array[N, T]`.

## Verification

`scripts/ci/msil-via-tir/slices.l` (8 of 10 functions lowered; `grown` and `middle` stay on the AST path for the three members above) and `bytes.l` (6 of 6), run both ways by `msil-via-tir-e2e.sh`.
