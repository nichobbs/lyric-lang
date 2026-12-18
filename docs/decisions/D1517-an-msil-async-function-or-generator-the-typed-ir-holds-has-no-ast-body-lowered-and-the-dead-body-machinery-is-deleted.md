# D1517: an MSIL async function or generator the typed IR holds has no AST body lowered, scanned or prepared, and the dead-body machinery is deleted (docs/70 phase 4c part 36)

**Status:** accepted; implemented. Step 4b-4 of the MSIL AST deletion (docs/70 section 13), the last of step 4. Follows D1516, D1515, D1087, D1091, D1298, D1490.

## Context

After D1515 and D1516 every function and member the typed IR holds is built as a header. `async` functions and generators were left out: their state machine class (`synthesizeAsyncSmPhaseBMsil`, `synthesizeGeneratorMsil`) still scanned the AST body for awaiters and yields, ran the closure-capture pre-pass over it, and kept the AST lowering of the body as the path taken when the typed IR refused it. The machinery that made an AST body harmless (`deadAstBodies`, `deadBodyOrPanicMsil`, `dropAstDiagnosticsOfTirBodyMsil`, `tirTakenOwners`, `tirAsyncTaken`, the `ownerDead` stub of `lowerFuncMsilScoped` and the `__lyric_lambda_owner` annotation) existed only because the AST bodies were lowered and then discarded.

## Decision

- **Async functions and generators are owned.** `tirOwnsFunctionMsil` no longer excludes `async`: a function the typed IR holds exactly once is owned whether or not it awaits or yields, so no lambda is lifted out of it (`liftLambdasMsil`, `computeLambdaBasesMsil`) and no stub or predicted row exists for one. The lambdas of an owned `async` function are built from the typed IR as closure classes of their own, as before (D1104).
- **No AST body is read to build the class.** For an owned function `synthesizeAsyncSmPhaseBMsil` does not scan the body for awaiter types (`collectAwaitTypesPhaseBMsil`), run the closure-capture pre-pass or lower the body, and `synthesizeGeneratorMsil` does not count its yields, run the pre-pass or lower the body; both read the declaration's header (parameter and result types) and the typed IR's state machine (`tirTryAsyncMsil`, `tirTryGeneratorMsil`). A state machine the typed IR refuses (no body, an overload, more fields than Pass 1 predicted with no rerun left) is a census fallback, which strict mode reports as I0004; the class is then built with no body, since the build fails.
- **The dead-body machinery is deleted.** `deadAstBodies`, `tirTakenOwners`, `tirAsyncTaken` (and `markAsyncTakenMsil`, `markItemOwnerTakenMsil` and the body counters), `dropAstDiagnosticsOfTirBodyMsil`, the `ownerDead` stub and the lambda-owner annotation are gone. `deadBodyOrPanicMsil` becomes `astLoweringErrorMsil`: a name or call the AST lowering cannot resolve in what it still lowers (below) is a diagnostic that fails the build, as it was in every strict build, never a panic.
- **What stays.** Pass 1's prediction of the state machine's and generator's field counts (`countSmFieldsMsil`, `countGeneratorFieldsMsil`, with `collectAwaitTypesPhaseBMsil` and `countYieldsInFuncBody` behind them) still reads the AST body: it is a count the rows after the class depend on, not a lowering, and the rerun of D1490 corrects it. Replacing it needs the class placed after the last method (as the classes of instances are, D1391) or a count taken from the typed IR; it is step 5.

## The AST-only residue step 5 must still handle

RESIDUE_PLACEHOLDER

## Verification

`msil-via-tir-e2e.sh` checks that the assembly of `async_lambdas.l` holds no lifted lambda; the other msil-via-tir, restored and consumer-project scripts, `jvm-via-tir-e2e.sh`, `ilverify-selfhosted.sh` (0 errors), `verify-reproducible-emit.sh` (manifest and closure) and the compiler self-test shards pass. The stdlib bundle and the `scripts/ci/msil-via-tir` fixtures built before and after hold the same methods, fields, member references and type references except for the removed lifted lambdas, their closure classes and the user strings and type specifications only they used.
