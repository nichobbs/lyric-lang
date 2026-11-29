# D894: the native TIR lowering takes `defer` inside a coroutine

Status: accepted (docs/70 phase 4a, part 11; D520 slice 57).

## Decision

`defer` inside an `async` function lowers from TIR. `lowerStmt` registered a deferred block (`TsDefer`) only outside a coroutine and recorded the problem "a defer in a coroutine" inside one, so such a function fell back to the AST path. The guard is removed: the block registers in the innermost scope's `LCtx.defers` as in a synchronous function, and runs at every exit through `popRefScope` and `releaseDownTo`, inline, in reverse declaration order, before the scope's references are released.

## Correction to D878

D878 says a `defer` in a coroutine stays on the AST path "until a suspend point inside a deferred block has a defined meaning". That over-states the reason. There was no semantic obstacle: the AST path already emitted the block inline at each exit, suspend points included, and the TIR lowering of an `await` inside a coroutine is an ordinary suspend point that can sit in the middle of a block lowered at a `return`. The gap was only that the TIR lowering had not been taught it. A deferred block that awaits therefore behaves as it does at any other statement position: the coroutine suspends there, the exit (the `return`, the `break`, the fall-off) resumes after it, and the task completes after the last block. `blockContainsYieldNative`, cited as the possible cause, concerns async generators, not `defer`.

dotnet and the JVM lower `defer` as `try { rest } finally { D }`; `defer_self_test.l` now also runs an `async` function with a fall-off and an early `return` on both targets, so the three backends are pinned to the same behaviour there. One backend differs: on dotnet a deferred block that itself awaits fails to compile (T0120, the async state machine's await pre-scan does not count awaits inside `defer` bodies), tracked in #9502; native handles it, pinned by `deferasync.l`, and the JVM is untested for that shape.

Covered by `scripts/ci/native-via-tir/deferasync.l` (fall-off, early `return` with a reference local, a block that awaits, `break` in a loop, a `Unit` function: the same output as the AST path, every function from TIR, a clean AddressSanitizer run in `native-via-tir-e2e.sh`).
