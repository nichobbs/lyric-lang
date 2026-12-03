# D1045: native generic instances with a fixed-array argument register from TIR

Status: accepted (docs/70 phase 4a, #8613; #9370 item 1; follows D1044).

## Decision

`tirInstArg`, which turns a monomorphised instance's type arguments into the layout types the AST path would give the same instantiation, covered scalars, records, unions, tuples, slices, lists, maps, function types and buffers, but not `array[N, T]`. An instance such as `Cell[array[3, Int]]` or `Option[array[2, Int]]` stayed unregistered, and every function that used it (a parameter, a local, a result) stayed on the AST path (`fixed_array_*` self-tests).

A fixed array of known length is now an argument: `NArray(elem, N)` when the element is inline (`arrayType`'s own rule, exposed as `tirInlineElemOk`), the list type when the element is a counted reference, and still unregistered for a value-generic length that is not a literal. This is the shape `tyToN` gives the same array type in a function body, so a function and its instance agree on the LLVM type.

## Consequences

The generic-instance census entries of the fixed-array self-tests clear. The other #9370 items (generic interfaces, TIR bodies for on-demand instances, the exclusion table, the AST-copy name guess) are unchanged.
