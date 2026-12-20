# D1298: a lambda in an `async` function lowers from the typed IR on dotnet; the AST's lifted bodies of a function the typed IR took are stubs (docs/70 phase 4c part 16)

**Status:** accepted; implemented. From the 4c part 15 inventory (#8613): `a lambda in an async function`.

## Decision

The typed-IR lowering builds each lambda as a closure class of its own (D1104), so it needs nothing from the AST lowering's lifted `__lambda_N` bodies. It refused a lambda in an `async` function (and an async generator) because the AST lowering of the state machine's body is skipped when the typed IR takes the MoveNext body, and that skipped lowering is what registers a lifted lambda's captures and closure class: the lifted body, still lowered, panicked (T0115) on the first capture it could not resolve.

Two changes make the lifted body follow the path that lowers its enclosing function:

1. The state-machine and generator lowering of the typed IR now sets up what a function body has: `lamStateFor(body)` (the captured-`var` heap cells) in place of an empty state, and the closure classes it made are committed to the build's closure table. `TirAsyncBody.closures` names them, so the code generator drops them when it turns the body away afterwards (the Pass 1 field count).
2. `liftLambdasMsil` marks every lambda lifted out of a top-level `async` function with the annotation `__lyric_lambda_owner` (`name/arity`, nested lambdas inherit their parent's owner), and `CodegenCtx.tirAsyncTaken` records each `async` function (and generator) whose body the typed IR took. `lowerFuncMsilScoped` emits a lifted body whose owner is in that set as a stub (`ret`), without lowering it. The method stays because `addPackageTokens` predicted its row. Lifted bodies are appended after the original items, so every owner has been lowered by then. A function the typed IR does not take keeps its lifted lambdas as before.

The lifted bodies of a function the typed IR lowers synchronously are untouched (they are still emitted and unused); they go with the AST lowering.

## Verification

`scripts/ci/msil-via-tir/async_lambdas.l` (9 of 9 functions from TIR, identical output on both builds): a capture of a parameter used after an `await`, a captured `var` written after an `await`, a nested lambda, a `Unit` lambda, a lambda passed to another function, and a lambda in an async generator.
