# D1242: the MSIL typed-IR lowering covers arrays of arrays and record element zero values (docs/70 phase 4c, part 12, slice 2)

**Status:** accepted; implemented. Extends D1241.

## Context

D1241 lowered `array[N, T]` as a `List[T]` for scalar, enum, `String` and record elements and left a copy, zero value or
record `.copy` of an array of arrays, and the zero value of a record element, as counted fallbacks. The AST lowering copies an
element that is itself an array in turn, and fills an array with each element's zero (`zeroExprFor`: a scalar's `0`, an enum's
first case, an array of zeros, a record whose fields are zeros).

## Decision

`emitArrayCopyOnStack` copies an array of arrays with a loop over the elements, each element copied by the same function (so a
three-deep array recurses); the loop's operands are locals. An array of anything else is `GetRange(0, Count)` as in D1241. A
record `.copy` copies a carried array field with it. `emitZeroOfTy` gives the zero of a scalar, an enum, an array (the zero
loop, recursively) and a non-generic record of the unit (each field's zero through `recordFieldTys`, then `newobj`);
`lowerZeroValue` fills an array with it. A slice of arrays holds each array as the `List<T>` it is
(`sliceListElemTy`), so `toSlice` of an array of arrays and a `slice[array[N, T]]` lower.

## Consequences

`scripts/ci/msil-via-tir/nested_arrays.l` pins the behaviours (output identical on both lowerings). A record element's zero uses
each field's zero, as the TIR's `XZeroValue` defines it; a declared field default that is not the zero is the AST lowering's
`zeroExprFor` and is not read here: a record with such a default as an array element keeps the zero of the field. `buffer[T]`
remains (after #9842), as do arrays of arrays in an equality and the generic instances with `out` parameters.
