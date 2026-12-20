# D1319: the MSIL TIR lowering compares `List`s of scalars, strings and unions element by element (docs/70 phase 4c, part 17, slice 6)

**Status:** accepted; implemented. Extends D1136 (union `Equals`) and D1318.

## Context

`==` and `!=` on two `List`s are structural (D172). The AST lowering emits the comparison through `emitStructuralCollEqMsil`; the TIR lowering refused it (`an operator on extern System.Collections.Generic.List`1[Bool]`), which left `Msil.Codegen.externStubsAgree` the one function of the compiler closure on the AST path for a reason other than `no TIR body`, and any user comparison of lists.

## Decision

For two lists of the same element type `el` the TIR lowering emits the loop itself: the counts are equal and, for each index, `Object.Equals` of the two boxed elements holds. `el` is a scalar other than a floating-point type (whose `Equals` and `==` differ at `NaN`), a string, or a union of the unit, whose case classes override `Equals` structurally (D1136); a list of anything else (records, nested lists, floating point, sets and maps) stays on the AST path with the reason `an operator on a List of <type>`. `externStubsAgree` leaves the strict mode tolerated set for this reason only where its element types are unions, strings and `Bool`: the host `List` prefix of `strictTolerated` is retired.

## Verification

`scripts/ci/msil-via-tir/list_eq.l`: 7 of 7 functions from TIR, identical on both paths.
