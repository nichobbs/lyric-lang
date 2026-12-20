# MSIL builds an async function or generator the typed IR holds without an AST body, and the dead-body machinery is deleted (D1517)

`synthesizeAsyncSmPhaseBMsil` and `synthesizeGeneratorMsil` no longer scan, prepare or lower the AST body of a function the typed IR holds (`tirOwnsFunctionMsil` now covers `async`); `deadAstBodies`, `deadBodyOrPanicMsil` (now `astLoweringErrorMsil`), `dropAstDiagnosticsOfTirBodyMsil`, `tirTakenOwners`, `tirAsyncTaken`, the `ownerDead` lambda stub and the lambda-owner annotation are deleted. D1517 lists the AST-only residue step 5 must handle.
