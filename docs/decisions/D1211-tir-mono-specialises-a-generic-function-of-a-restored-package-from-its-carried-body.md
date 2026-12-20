# D1211: `Tir.Mono` specialises a generic function of a package the bundle does not hold from the body its interface carries (docs/70 phase 3c part 11, §9.4)

**Status:** accepted; implemented (the consumer half; the encoding is D1175, the wiring of the backends' hidden exports is 4b and 4c's). Extends D500, D1175.

## Context

A package interface carries the TIR body of each exported generic function (D1175, `readCarriedBody`). `Tir.Mono` only instantiated a generic whose declaration is in the bundle, so a call of a restored package's generic stayed generic and was counted as `generic callee without a declaration`; the pipeline copied the source of such functions instead (`generic_carry.l`).

## Decision

`MCtx` holds an optional provider `(SymbolId) -> Option[CarriedBody]`, given through the new `monoBundleCarried(interner, bundle, functionsOnly, showFns, carried)`. When a call names a generic function with no declaration in the bundle, `instCallee` asks the provider; on `Some`, the body's `TFnDecl` and the declarations it names (`CarriedBody.entries`) are registered in the context and the instance is made exactly as for a function of the bundle (fresh node numbering, so the decoded nodes' id 0 never matters). A `None` is the earlier behaviour (the call stays, counted unresolved, the caller tainted). The provider is the pipeline's, built over `readCarriedBody` with the consumer's `DefPathInterner`; the instance of a carried generic is placed with the instances package because no package of the bundle declares it.

`generic_carry.l` is deleted only when the interface (D1175), this hook and the backends' hidden exports (4b, 4c) have all landed.

## Verification

`tir_mono_self_test.l`: a call of `Lib`'s `ident[T]` with only `App` in the bundle stays unresolved without a provider and is instantiated, verified (`verifyMonoBundle`) and not counted unresolved with one.
