# D952 - The dotnet timers never fire before their deadline (#9419)

**Status:** shipped (`lyric-stdlib/std/_kernel/task.l`, `time_host.l`, the console and process kernels; #9419)

## Context

#9419: `http_timeout_tests.l` reported a stalled body ended at 399 ms for a 400 ms deadline. On dotnet `makeCancelSourceTimeout` was `CancellationTokenSource(int)`, whose timer counts a millisecond tick clock: against a monotonic clock read before the source was created, 779 of 2000 short timers fired early, up to 2.8 ms. `Task.Delay` showed the same (10 of 800 early, up to 3.7 ms). A fixed margin cannot fix it, because the error is the tick granularity. The JVM kernel compares `System.nanoTime()` lazily and native uses `CLOCK_MONOTONIC` with rounded-up waits, so neither fires early. #9420 loosened the test's lower bound as a stopgap; this entry replaces that.

## Decision

A deadline never passes before the monotonic clock says it has, on every target. On dotnet a BCL timer is only a wake-up:

- `Std.TimeHost` gains `hostDeadlineAfterMs` and `hostMillisUntilDeadline` (whole milliseconds left, rounded up, `0` once passed).
- `Std.Task` (dotnet kernel): `CancellationTokenSource` is now a record over the BCL source plus, for a deadline source, a second source that stops the timer chain (the JVM and native twins already use records). `armDeadlineTick` arms a `CancellationTokenSource(left)` tick whose `Register(Action)` callback checks the deadline: it runs the deadline action when the monotonic clock agrees and arms a fresh tick for the remainder otherwise. `cancelSource` and `disposeSource` cancel the stop source, which disposes the pending tick and ends the chain, so a disposed source leaves no timer (on the JVM and native the deadline is a lazy check with no timer, so a disposed source's token still reads cancelled after its deadline; that is not a cross-target guarantee and is untested). Nothing blocks a thread while waiting.
- `delay` and `delayWithCancel` complete a `TaskCompletionSource` from the same chain instead of returning `Task.Delay`. `delayWithCancel` links the caller's token (`CreateLinkedTokenSource`) so a cancelled token cancels the task and disposes the link.
- `runActionWithin` (`runWithin`) and the three `Task.Wait(ms)` sites (`Std.ConsoleHost`, `Std.ProcessCaptureHost`, `Std.ProcessPipedHost`) wait again for the remainder while the monotonic clock says time is left.
- A non-positive `ms` in `makeCancelSourceTimeout` is an already-elapsed deadline (the JVM and native behaviour). `Timeout.Infinite` (`-1`) was never a documented value.

The chain is pure Lyric over `extern type` and the `@externTarget` delegate bridging of D122 (`CancellationToken.Register(Action)`); no F# or C#. Socket-level `ReceiveTimeout` and `SendTimeout` are OS timeouts and `Std.TcpHost` already rechecks its own monotonic deadlines (`millisUntil`), so they are unchanged. `SemaphoreSlim.Wait(0)` is a try-acquire, not a timer.

## Tests

`task_tests.l`, on dotnet and the JVM (native through `task_native_tests.l`'s own suite): 2000 deadline sources of 5 to 29 ms swept every millisecond and measured against a clock read before creation (none early; the old kernel fails with 779 early), `cancelSource` cancels a deadline source, a zero deadline is already elapsed, 600 `delay` calls never end early, and 100 `runWithin` timeouts are never reported early. `http_timeout_tests.l` has its 400 ms lower bound back.
