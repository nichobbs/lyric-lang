# D1230: an interface method whose signature names `Self` gets its symbol entry at a bound call (docs/70 phase 3c part 12)

**Status:** accepted; implemented. Fixes a user-visible I0003 on a generic call of an interface method that takes or returns `Self`.

## Decision

A call `x.pk(y, c)` inside `viaBound[T](..) where T: Pick`, where `pk` takes or returns `Self`, has the signature the checker instantiated at the receiver: each `Self` is `T`, the calling function's own type parameter. `noteFuncSymN` converted that signature in a fresh `TyConvCtx` that knows no binder for `T`, so the conversion failed ("a type parameter with no registered binder"), the failure was dropped, and the call's `Interface` callee had no symbol entry: the verifier reported "interface method #N is not defined by any loaded package" as I0003, a user-visible ICE. `tsigOf` now converts in a context that copies the calling function's binders (`forkBinders`), so `T` resolves; the callee's own owners are bound on the copy, so the caller's context is left alone.

## Verification

`tir_build_self_test.l`: the bound call builds and verifies, and builds with no recorded I0002. `scripts/ci/tir-builder-shapes-e2e.sh` `self_typed_bound_call` builds and runs it (exit code 0 on dotnet).
