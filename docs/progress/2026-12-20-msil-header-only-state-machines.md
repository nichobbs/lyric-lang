# MSIL builds an async function or generator the typed IR holds without an AST body, and the dead-body machinery is deleted (D1517)

`synthesizeAsyncSmPhaseBMsil` and `synthesizeGeneratorMsil` no longer scan, prepare or lower the AST body of a function the typed IR holds (`tirOwnsFunctionMsil` now covers `async`); `deadAstBodies`, `deadBodyOrPanicMsil` (now `astLoweringErrorMsil`), `dropAstDiagnosticsOfTirBodyMsil`, `tirTakenOwners`, `tirAsyncTaken`, the `ownerDead` lambda stub and the lambda-owner annotation are deleted. D1517 lists the AST-only residue step 5 must handle.

Coverage: the state machines and generators built from the header alone are exercised at run time by the existing `async_sm_self_test.l`, `async_spawn_self_test.l`, the async and generator fixtures of `scripts/ci/msil-via-tir/` and the restored async self-tests, all of which pass; `msil-via-tir-e2e.sh` adds the check that `async_lambdas.dll` holds no lifted lambda.
