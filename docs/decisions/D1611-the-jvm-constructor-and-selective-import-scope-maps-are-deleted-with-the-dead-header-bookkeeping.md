# D1611: the JVM constructor and selective-import scope maps are deleted with the header bookkeeping that read them (docs/70 phase 4b, #8895, first slice)

**Status:** accepted; implemented. Follows D1438.

## Context

#8895 asked for the JVM backend's import-scope maps to go once it lowers from the typed IR. Since D1438 no function body is lowered from the AST: `lowerFunc` only emits `@externTarget` wrappers and the default-return stub of a bodyless function. A trace from the bridge's entry points found that `~ctor-import~`, `~ctor-sel~`, `~ctor-pkgs~`, `~ctor-tpkgs~`, `~ctor-own~` and `~selimport~` only reached `recordParamClassOf`, whose results (parameter narrowing and the recorded types of locals) are read by nothing once no body follows the parameter prologue. The closure-capture pre-pass, the recorded generic arguments and element types of parameters and the `FuncCtx.ctors` registry were in the same state.

## Decision

Delete them: the `~ctor-*` and `~selimport~` writers (including the selective-import list of restored packages' markers), `recordParamClassOf` and the constructor-resolution chain behind it, the parameter-narrowing pass of `setupStaticParamSlotsAndHolders` (which also drops a redundant `checkcast` from extern wrappers), the closure-capture pre-pass and its name walkers, `recordDeclaredElemType`, `recordParamGenericArgs`, the annotated-closure-return recording, and the `FuncCtx` fields only they wrote (`varGenericArgs`, `varGenericArgsUndo` with its log record, `funcValRetTypes`, `ctors`).

## What remains of #8895

`~import~`, `~wimport~`, `importAwareRegistry`'s overlay and the import narrowing of `externTypes` are still read: method-header types come from the AST `TypeExpr`, and the call-reachability graph built before the middle end binds bare names through the overlay. Replacing those is the next slice.

Other `FuncCtx` fields have had no reader since D1438 too (the loop, defer, structured-concurrency, hoisting and module-value state of the deleted body lowering). Removing them re-threads the signatures of the item lowering and is left to the next slice.

## Verification

The JVM self-tests (`lyric-compiler/jvm/*_self_test.l`, `lyric-compiler/lyric/jvm_*_self_test.l`, `emitter_project_self_test.l`) on `--target jvm`, and `scripts/ci/jvm-via-tir-e2e.sh`.
