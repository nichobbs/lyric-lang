# D1311: a `Unit` parameter is an `object` slot holding null on the typed-IR path, as on the AST path (docs/70 phase 4c part 16)

**Status:** accepted; implemented. From the 4c part 15 inventory (#8613): `Unit-typed parameters and arguments (D271)`. No builder or `Tir.Mono` change is needed (the question 4c part 15 left for 3c part 14): the representation is the AST path's, which is the specification until it is deleted.

## Decision

D271 makes a parameter of type `Unit` an `object` the caller fills with null (`void` has no signature encoding; the AST lowering's tables type it `Unit`, the emitted signature says `object`). The typed-IR lowering refused every function with a `Unit` parameter and every call with a `Unit` argument. Now:

- `paramMsilTy` is `msilTyOf` except that `Unit` is `MObject`; the function lowering, the instance header (`tirInstanceHeaderProblem` and the instance candidates) use it, and a `Unit` parameter whose AST signature entry is `Unit` is accepted as that header.
- A read of a `Unit` parameter is a `Unit` expression and makes no value (as every `Unit` local read).
- An argument of type `Unit` is evaluated for its effects and followed by `ldnull` when the callee's parameter is such a slot (`isUnitParamTy`: `Unit` or `object` in the callee's registered types); any other callee still refuses it.

An `async` function with a `Unit` parameter and a `Unit` argument of a host call or of a method of a generic type stay on the AST path with their reasons.

## Verification

`scripts/ci/msil-via-tir/unit_params.l` (5 of 6 functions from TIR, identical output on both builds; the sixth is the AST monomorphiser's copy of `first`): a function with a `Unit` parameter, one that relays its own, and a generic function instanced at `Unit`.
