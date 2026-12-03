# The dotnet timers never fire before their deadline (D952, #9419)

## What shipped

- `Std.Task` on dotnet no longer uses `CancellationTokenSource(int)` or `Task.Delay`, whose millisecond tick clock ended timers up to about 3 ms early. `makeCancelSourceTimeout`, `delay` and `delayWithCancel` use a BCL timer only as a wake-up and complete once the monotonic clock shows the deadline has passed; `runWithin` and the console and process `Task.Wait(ms)` sites wait again for the remainder. Disposing or cancelling a deadline source stops its timer.
- `CancellationTokenSource` is a record on dotnet, like the JVM and native twins. `Std.TimeHost` has `hostDeadlineAfterMs` and `hostMillisUntilDeadline`.
- `task_tests.l` pins it (2000 deadline sources, 600 delays, 100 `runWithin` timeouts, dispose and cancel); `http_timeout_tests.l`'s 400 ms lower bound is restored and the `timerSlackMs` constant removed, replacing the stopgap in 2026-12-05-http-stalled-body-timer-slack.md.
- `docs/01` and the book's standard library chapter state the guarantee. See D952.
