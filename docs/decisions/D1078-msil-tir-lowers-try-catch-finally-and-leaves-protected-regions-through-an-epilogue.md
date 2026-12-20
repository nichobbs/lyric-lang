# D1078: the MSIL TIR lowering lowers try/catch/finally, and a jump out of a protected region leaves (docs/70 phase 4c part 3)

Status: accepted; shipped. Control flow with protected regions, the first half of part 3 of D961's plan.

## Decision

1. **Protected regions are tracked, not guessed.** `LCtx.tryDepth` counts the try bodies and catch handlers around the code being lowered, and every `LoopLabels` records the depth the loop was entered at. A `break` or `continue` whose loop is shallower than the current depth emits `leave`; otherwise `br`. The CLR forbids `br` out of a protected region, and the same rule the AST path has (`emitLoopJumpMsil`).
2. **`return` inside a region goes through an epilogue.** The value is stashed in a lazily allocated `retSlot` local and the code `leave`s to one epilogue label, which `lowerTirFunction` places after the body (`ldloc retSlot; ret`), so any enclosing `finally` runs before the function returns. Outside a region `return` stays a bare `ret`. This is `fctx.epilogueLabel` / `emitEpilogueMsil` of the AST path.
3. **`TsTry`** lowers to a try body, one `catch` clause per `TCatch` and an optional `finally`, with the EH clauses in the shape of `lowerTryCatchMsil`: every catch names `System.Exception` (the AST path ignores the clause's type name), the binding is stored in an `Object` local (`TException` maps to `MObject`) or popped, the catch tail and body `leave` to the label after the try, the `finally` covers the try and the catches. A try with neither catch nor finally is its body. A try that yields a value needs no special form: the builder already makes it a `var` assigned by the body and each catch (a `var` with no initializer is declared and left to `.locals init`).
4. **`throw`** of a value of type `Exception` (a caught binding) is the value then `throw`; any other thrown type is a fallback.
5. **Label liveness.** `emit` treats `leave` like `br` (it targets its label and ends the straight-line code); a handler's first label is live regardless of what precedes it; the label after a try is live only if some path `leave`s to it, so a try whose body and catches all return leaves the following code dead.

The AST path remains the specification of what compiles; a stack that is not empty on entering a try (a try inside an operand list) is not repaired here, as it is not on the AST path.

## Verification

`scripts/ci/msil-via-tir/trycatch.l`: statement and value forms, `return` in a body and in a catch, `break`/`continue` through a `finally` in a loop, nested try. Run both ways by `msil-via-tir-e2e.sh` (all 8 functions lowered from TIR, outputs identical) and `make ilverify`.
