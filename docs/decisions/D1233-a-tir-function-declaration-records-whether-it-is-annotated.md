# D1233: a TIR function declaration records whether it declares annotations (docs/70 phase 3c part 12)

**Status:** accepted; implemented. Asked for by the coordinator as the condition for deleting the JVM and MSIL AST lowerings.

## Decision

D1222's hidden-export rule (a non-`pub` top-level function other than `main`, a `__` helper or an annotated one) reads the AST `FunctionDecl`'s visibility, name and annotations. `TFnDecl` had the first two (`isPublic`, the symbol's name) but not the third, so a backend without the AST could not compute the marker. `TFnDecl.annotated` is `fn.annotations.count > 0`, set by the builder and carried through `Tir.Mono` and `Tir.Contracts`' reconstructions of the declaration. No `TSymEntry` field: a consumer calling a hidden helper needs only its signature and its normal name.

## Verification

`tir_build_self_test.l`: of `func plain`, `@pure func marked` and `pub func shown`, exactly the marked one is annotated.
