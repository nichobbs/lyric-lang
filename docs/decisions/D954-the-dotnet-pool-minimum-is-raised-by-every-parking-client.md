# D954 - Every client that parks a pool thread raises the dotnet pool minimum

**Status:** accepted, implemented in `Std.HttpServerHost` (dotnet kernel), `Std.HttpEngine.H2Client` and `Grpc.Client` (#9514)

## Decision

`lyric-grpc/tests/client_h2_tests.l` "server streaming: closeStream cancels the call and wakes a blocked reader" read `end` instead of `Cancelled`. The failure was not an ordering bug between the call's cancellation and its terminal event: `closeStream` ran before the test's reader task had called `nextMessage` at all (a debug trace showed `nextMessage` finding the stream already unregistered), so the reader got the documented "closed stream reads `Ok(None)`" answer. The reader task started late because `startTask` is `Task.Run` on dotnet and the pool was starved: the test server's accept loop and connection task, the `H2Client` reader and the channel janitor each park a pool thread for their life, which on a four-core machine is every thread the pool creates without its slow injection (about one per 500 ms to one per second). Twelve parked tasks on a default pool took 7.5 s to all start; 150 took 31 ms once the minimum was 200.

Servers already call `ensureThreadCapacity` for this reason (D780, D786); clients that park threads did not. Now:

- `H2Client.h2Connect` calls `ensureThreadCapacity(1)` before it starts the connection's reader, and `Grpc.openChannel` calls it before it starts the janitor. The floor of 200 workers covers the caller's own tasks.
- `ensureThreadCapacity` is monotonic and thread safe: it records the largest minimum asked for and never asks the pool for a lower one, so a client's small request cannot undo a server's sizing.

The test, its bounds and its assertions are unchanged. The JVM and native kernels are unaffected: their `startTask` is a virtual thread and a `pthread`, neither of which queues behind a pool.

## Tests

`http_server_host_tests.l`: 150 parked tasks all start within 10 s after `ensureThreadCapacity(1)` (the file's first test, so the pool is still at its default). The grpc test passed 50 consecutive runs on dotnet (and the JVM) after the change; before it, it failed every run on this machine.
