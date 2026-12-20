# D1295: an `await` of a host `Task` lowers from the typed IR on dotnet (docs/70 phase 4c part 15)

**Status:** accepted; implemented. Seventeen functions of the compiler's self-tests stayed on the AST path with `an await whose result type is not the task's` (`await Std.Task.delay(5)` in an async function or a test body).

## Decision

`Std.Task.delay` returns the BCL `Task` as an `extern type`, and the checker types `await` of such a value as the task itself, not `Unit`. The awaiter's `GetResult` leaves nothing, so the lowering found the node's type (the task class) different from the task's result (`void`). When the node's type is exactly the awaited task type and the result is `void`, `lowerAwait` and `lowerBlockingAwait` now leave `null` after `GetResult`: the value is the completed task's, which nothing reads, and the evaluation stack agrees with the node's type. The failure message now names both types.

## Verification

`scripts/ci/msil-via-tir/awaithost.l` (4 of 4 functions from TIR, identical output on both builds): an async function that awaits `Std.Task.delay` and returns, one that awaits it and yields `3`, and a plain function that blocks on it.
