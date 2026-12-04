# D994 - The JVM TIR lowering runs a `finally` or `defer` body at every exit of its region (docs/70 phase 4b, slice 31)

**Status:** accepted and implemented.

## Context

`try`/`finally` and `defer` kept 39 or more functions on the AST path, which replays the finalizer at every exit of its region (`lowerDeferRegion`, `replayDefers`). TIR carries the finalizer as the `finally` field of `TsTry` and `TsDefer` as a statement of a block, so the lowering needs the same shape without the AST's inference.

## Decision

1. **A region is a finalizer body plus a stack entry.** `LCtx.fins` is the stack of open finalizers, innermost last. `beginFin` opens a region (a label and a `nop` so no exception-table segment is empty), `endFin` closes the innermost one. A `finally` is the region around the `try`'s body and its handlers; a `defer` is the region around the rest of its block and the block's tail (`lowerBlockFrom`).
2. **Every way out of a region runs the finalizer.** The fall-off runs it inline (a value the block yields waits in a temporary); `return` stores its value, replays every open finalizer, innermost first, and then returns; `break` and `continue` replay the finalizers opened since the loop began (`LoopLabels.finDepth`); and a catch-all handler over the region (`Throwable`) stores the exception, runs the finalizer and rethrows.
3. **A replay is not protected by its own handler.** Running a finalizer inline closes the current exception-table segment and reopens one after it, and the finalizers opened inside the region are out of scope while it runs, so a `return` in a finalizer replays only the outer ones and an exception it throws does not run it again. Handlers are emitted after the code of their region, inner regions first, so the exception table lists the innermost handler first.
4. **A lambda is a separate context** with its own empty stack, so a finalizer of the enclosing function never runs on a lambda's `return`.

## Tests

`scripts/ci/jvm-via-tir/finals.l`, run both ways by `jvm-via-tir-e2e.sh` with every function lowered from TIR: the fall-off, an early `return`, `continue` and `break` in a loop, a panic through a `finally` with an outer `catch`, nested `finally`, `defer` on the fall-off and with an early `return`.
