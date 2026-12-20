# D1241: the MSIL typed-IR lowering covers `array[N, T]` as a `List[T]` for scalar, enum, `String` and record elements (docs/70 phase 4c, part 12, slice 1)

**Status:** accepted; implemented. Extends D167 and D1133.

## Context

The census over `fixed_array_self_test.l`, `inout_array_element_self_test.l` and `buffer_self_test.l` lowered 24 of 208
functions from TIR: `Msil.TirLower` had no case for `TArray`, `XArrayCopy`, `XZeroValue` or `IkArray`. On dotnet an
`array[N, T]` is a `List[T]` (D167); the AST path lowers it in a shared AST pass (`array_ops.l`) into list operations and loops, so
a TIR lowering must reproduce the same representation and the same observable behaviour. The JVM lowers arrays to real arrays
(D1246 lowers buffer handles there), so a shared TIR pass that forces list operations would undo that; the lowering is MSIL's own.

## Decision

`TArray(len, T)` maps to `List<T>` (`MConcreteList`), so parameters, locals, results, fields and literals of an array lower. In
`Msil.TirLower`:

- A read, write or `+=` of `a[i]` checks `0 <= i < N` first and panics with the AST lowering's text, `index i out of range for
  array[N]` (`emitArrayIndexCheckAs`); the index may be an `Int`, a `Byte` or a `Long` (a `Long` is compared at its own width and
  then narrowed).
- `a.length` is the constant `N` and `a.toSlice()` is `List.ToArray()`.
- `XArrayCopy` and the copy a record `.copy` makes of a carried array field are `GetRange(0, Count)` through a new list operation
  `LoGetRange`: the AST lowering adds each element to a fresh list, copying an element only when it is itself an array and sharing
  any other (a record keeps its identity), which is what `GetRange` does for every element that is not an array. The declared field
  type (`TirLowerEnv.recordFieldTys`) tells an array field from a `List` one.
- `XZeroValue` of an array of scalars or enums is a loop that adds `N` zeros, with the operands in locals, so it is one loop for any `N`.
- `a == b` and `a != b` of arrays of scalars compare pairwise in a loop.
- An array or list element passed as an `out` or `inout` argument goes through a temporary local's address and is stored back
  after the call returns; a call that panics stores nothing (`ElemWriteBack`).
- `for x in a` is the list loop.

A copy, zero value or equality of an array of arrays, a zero value of a record element, `array.toSlice` of an array of arrays and
`buffer[T]` are not in this slice and stay counted fallbacks with their reasons (the next slices, D1241's follow-ups).

## Consequences

The three self-tests run through the TIR lowering with the AST path's results; `scripts/ci/msil-via-tir/fixed_arrays.l` pins the
behaviours above (output identical on both lowerings, including the panic). The census lowers 88 of 143 functions of
`fixed_array` and `inout_array_element`, up from 24 of 208 for all three (the rest: arrays of arrays, `buffer[T]`, instances of
generic functions with `out` parameters, and the AST-monomorphised copies with no TIR body).
