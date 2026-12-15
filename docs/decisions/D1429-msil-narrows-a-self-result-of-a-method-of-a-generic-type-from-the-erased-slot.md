# D1429 - MSIL narrows a `Self` result of a method of a generic type from the erased slot (docs/70 phase 4c part 24)

**Status:** accepted; implemented (#10043: `impl_generic_target_self_test.l`, "a call of a generic function: `Box[T]::$impl(Mergeable)::pickSelf`").

## Problem

A method of an `impl[T] I for Box[T]` that returns `Self` has the slot's erased `object` as its result (the AST lowering registers `methodRetIsSelf`, D-progress-753). The registration of the methods of generic types (D1299) left such a method out, so a bare sibling call (`pickSelf(false, other).value` in `twice`) stayed on the AST path.

## Decision

The method is registered with `TirGenericMethod.retSelf`; the call narrows the `object` it returns to the closed type the TIR gives the call (`castclass` of the closed generic instance), as the AST lowering does at the call site, and a closed generic instance is a valid argument for an `object` parameter (`erasedParamTakes`). `impl_generic_target_self_test.l` lowers 19 of 19 functions in strict mode.

## Verification

`scripts/ci/msil-via-tir/generic_self_result.l` (3 of 3 from TIR, output identical to the AST build at `Int` and `String`).
