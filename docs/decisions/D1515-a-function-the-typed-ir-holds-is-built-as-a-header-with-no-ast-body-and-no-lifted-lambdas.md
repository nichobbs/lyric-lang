# D1515: a function the typed IR holds is built as a header, with no AST body and no lifted lambdas (docs/70 phase 4c part 34)

**Status:** accepted; implemented. Step 4a of the MSIL AST deletion (docs/70 section 13). Follows D1510, D1104, D1298.

## Context

The typed IR is the only MSIL body lowering (D1510), but the AST lowering still ran over every function, produced a body the typed IR replaced (`tirTryMsil`), and had its diagnostics discarded (`deadAstBodies`, `deadBodyOrPanicMsil`, `dropAstDiagnosticsOfTirBodyMsil`). The lambdas the AST lowering lifted out of such a body were stubs (`ownerDead`), built nowhere, with a `MethodDef` row each that `addPackageTokens` predicted.

## Decision

- **A header-only path.** `lowerFuncHeaderMsil` builds the flags, name, parameter types and result type of a plain function and lowers no body. It and `lowerFuncMsilScoped` read the same two helpers (`funcDeclRetMsil`, `funcDeclParamMsil`), so the header the typed IR's body attaches to is the one the AST lowering would have made.
- **Which functions.** `tirOwnsFunctionMsil`: a function with a body that is not a lifted lambda, an `@externTarget` stub, a P/Invoke or callback trampoline, a hosted lambda or an `async` function, and that the typed IR holds exactly once (`TirLower.tirFindFunctionIn`, which needs no `TirLowerEnv`: one is cached from the rows the code generator has reserved by then, so it must not be built while lambdas are lifted). Such a function is lowered by `lowerFuncHeaderMsil` and `tirTryMsil` alone.
- **One predicate for the lift and the lowering.** `tirOwnedItemMsil` is passed to `liftLambdasMsil` and `computeLambdaBasesMsil`: no lambda is lifted out of an owned function, so there is no dead stub and no row predicted for one, and the two walks agree on the numbering. In a project build the bundle's typed IR is now built before the packages are lifted and tokenised (it reads nothing the lift writes), so the predicate has the units it asks.
- **What stays.** `deadAstBodies` and its diagnostics trimming remain for the members of records, `impl` blocks, protected types, interfaces, async functions and generators, whose AST bodies are still lowered (step 4b). The output of a build changes only by the removed `__lambda_N` rows of owned functions.

## Verification

`msil-via-tir-e2e.sh` (the new `lambdas_plain` fixture builds from the typed IR and its assembly holds no `__lambda_N`), the other msil-via-tir, restored and consumer-project scripts, `ilverify-selfhosted.sh`, and `verify-reproducible-emit.sh` (manifest and closure) pass.
