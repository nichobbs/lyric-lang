# D1528: the MSIL bridge feeds the AST monomorphiser nothing, and the join of an async instance to an AST copy is deleted (docs/70 phase 4c, step 6 of the MSIL AST deletion)

**Status:** accepted; implemented. Step 6 of the plan in D1473; follows D1527 and D1383 (a package skips the AST monomorphiser).

## Context

Every MSIL package has skipped `Lyric.Mono` since D1383 (`pipeSkipsAstMono` has no package that keeps it): `pipeCheckAndMono` returns before it monomorphises, so the generic functions the bridge collected for it (the stdlib's generic, non-generic and union-constructor declarations and the `mapGet` stub, the in-bundle and restored dependencies' generics) were only elaborated (`elaborateImportedGenerics`) and thrown away, and `pipeReplacePackageGenerics` kept the list in step with each package's elaborated generics for a monomorphiser that did not run. The typed IR monomorphises (`Tir.Mono`). The async instances `Tir.Mono` makes of generics were still matched against an AST copy of the generic that could not exist.

## Decision

- **No AST-mono inputs.** Both bridge entry points pass an empty list of generic functions to `pipeCheckAndMono` and set `skipAstMono = true` (`skipAstMonoMsil` is deleted). `collectStdlibGenericFuncs`, `collectStdlibNonGenericFuncs`, `collectStdlibUnionCtorDecls`, `collectStdlibInferenceOnlyGenericFuncs`, `collectInBundleGenericFuncs`, `collectInBundleNonGenericFuncs`, `collectInBundleUnionCtorDecls`, `collectRestoredGenericFuncs` and `collectRestoredUnionCtorDecls` are deleted with the lists, and the per-package `pipeAddElaboratedGenericFuncs` / `pipeReplacePackageGenerics` step. The interface and record declarations the checker uses for return inference stay. A single-file build no longer elaborates every stdlib generic.
- **No AST copy of an async generic.** An instance `Tir.Mono` makes of an `async` generic is always a state machine (or generator class) of its own, as D1391 made it when no copy matched; `asyncInstCopyKeyMsil`, `asyncInstJoinedMsil`, `asyncInstCalleeMsil`, `asyncInstOfCopyMsil`, `AsyncInstMsil`, `CodegenCtx.asyncInstances`, `asyncInstBySym`, `asyncInstCopy` and `TirLower.tirTryAsyncInstance` are deleted. A user function that happened to be named `<generic>__...` can no longer be mistaken for a copy.
- **Dead checker outputs.** `CodegenCtx.methodCallArities`, `memberRecvClasses` and `originCalleeSites` (and the `useMethodCallAritiesMsil`, `useMemberRecvClassesMsil` setters and the per-package lists that fed them) had no reader since D1527; the bridge passes empty maps for the two pipeline outputs it no longer keeps.

## Not covered

`calleeSites` (read by `qualifyDefaultCalleesMsil` when a function's default expressions are registered) and the pre-scan registries are the typed IR's to replace, which is step 7 with `generic_carry.l`.

## Verification

The msil-via-tir, restored and project e2e scripts, the dotnet compiler self-tests and `ilverify-selfhosted.sh`, as for D1527; `async_generic_instance.l`, `async_generic_more.l`, `async_generic_skip/` and `async_generator_*` cover the instances.
