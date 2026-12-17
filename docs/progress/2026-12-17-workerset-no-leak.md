# Std.HttpServerHost.WorkerSet no longer leaks per-task state (#9341)

`workerAdd` posted a completion credit per task and `workerJoinAll` was the
only consumer, so a long-lived set that was never joined overflowed the dotnet
`SemaphoreSlim` after about 2^31 tasks, and the native twin kept a joinable
thread, its tid and its closure for every task. The three twins now share one
design: a live-task count, a joiner count and an `idle` semaphore that a
finishing task posts to only for the `workerJoinAll` callers waiting at that
moment. Native builds `workerAdd` on `tryStartTask` (detached threads), so a
finished task leaves nothing behind. `http_server_host_tests.l` checks that a
set nobody joins ends with `pending == 0` and no credit; the existing join
contracts are unchanged.
