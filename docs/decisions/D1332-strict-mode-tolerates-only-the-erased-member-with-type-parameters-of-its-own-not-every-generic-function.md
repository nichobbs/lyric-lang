# D1332: strict mode tolerates the erased member with type parameters of its own, not every generic function (docs/70 phase 4c part 17)

**Status:** accepted; implemented. Narrows D1320, whose tolerated reason "a generic function" also covered a free generic function that wrongly reached the lowering.

## Decision

A function with type parameters that reaches the TIR lowering is refused with `genericFnReason`: "an erased member with type parameters of its own" when it is a member of a generic type with type parameters beside its owner's (`typeParams.count > ownerParamCount > 0`, the member D1320's instances stand beside), "a generic function" otherwise. `strictTolerated` names only the first, so a generic function `Tir.Mono` should have instantiated and did not is `I0004` in a toolchain package again.

## Verification

`scripts/ci/msil-via-tir/own_params.l` expects the new reason for its two erased members; the strict builds of the standard library bundle and the compiler closure stay free of `I0004`.
