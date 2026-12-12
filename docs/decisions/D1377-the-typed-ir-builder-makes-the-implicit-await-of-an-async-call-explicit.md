# D1377: the typed IR builder makes the implicit await of an async call explicit (docs/70 phase 4c part 20)

**Status:** accepted; implemented. Extends D1087 and D1274; settled with the coordinator (the typed IR carries no inference a backend has to redo).

## Context

An unawaited call of an `async func` inside an `async func` awaits in place (docs/01 section 7.1); the checker records such a call (`SymbolTable.asyncCallSites`, keyed by the call's span, #7838). On the AST, `Lyric.Propagate.implicitAwaitCall` wraps each recorded call in an explicit `EAwait` before lowering, but the typed IR is built from the checked file before that rewrite, so the builder produced a bare `XCall` and every backend rediscovered the await from the callee. For the await-hoist pass (`Lyric.Tir.AwaitHoist`, which looks for `XAwait` only) that meant an implicit await with operands ahead of it was never hoisted, and the MSIL lowering refused it: "an await while operands are on the evaluation stack" (`"<" + label(5) + ">"`, `Lyric.AsyncImplicitAwaitSelfTest::asyncCases`).

## Decision

`buildExpr` wraps a call the checker recorded in `asyncCallSites` in an `XAwait` when the body being built is an `async func` and the call is not inside a lambda (a lambda's body is not the function's) and is not already the operand of an `await` or `spawn` (`awaitedCalls`, set by `buildAwaitOperand`). The decision is the checker's; the builder only reads it. A call in a function that is not `async` stays a bare call, which a backend blocks on as before.

## Verification

`scripts/ci/msil-via-tir/implicit_await_operand.l` (5 of 5 functions from TIR, was 4 of 5): the AST and TIR builds print the same. The builder, verifier and await-hoist self-tests, the JVM and native async suites are unchanged (see the pull request).
