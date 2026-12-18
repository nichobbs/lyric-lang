# D1506 - `semWaitFor` in `Std.HttpServerHost` and a capacity notification on `H2ClientConnection` replace the polling in the gRPC client pool (#9403)

**Status:** accepted. Extends D786 (the concurrency seam) and D800 (`H2Client`). The `H2Client` reader's own tick is not changed here; see "Not done" (D1508).

## Context

`Std.HttpServerHost` had no timed wait. `Grpc.Client`'s pool therefore polled: a call queued behind a full connection slept 2 ms between attempts and contended on the pool guard each time, and the idle-connection janitor slept in a loop that `closeChannel` could not interrupt.

## Decision

1. **`semWaitFor(s: Semaphore, timeoutMs: Int): Bool`** on dotnet, the JVM and native: wait up to `timeoutMs` for a credit, take it and return `true`, or return `false` when the time passes (zero tries once, like `semTryWait`; a negative timeout is a contract violation, `requires: timeoutMs >= 0`). dotnet: `SemaphoreSlim.Wait(int)`. JVM: `Semaphore.tryAcquire(long, MILLISECONDS)`. Native: `lyric_sem_timedwait(s, timeout_ns)` in lyric-rt (POSIX: a condition variable on the monotonic clock, looping over spurious wakeups and credits another waiter wins; Windows: `SleepConditionVariableSRW` with the remaining time; wasm32: one thread, so nothing can post while it waits: it takes a credit if there is one and otherwise sleeps out the timeout with `lyric_sleep_nanos` and reports a timeout, so a caller that paces itself with the call does not spin; the wasm32 build is the only place this branch compiles and CI's wasm job is its check). macOS has no condition-variable clock attribute, so the wait uses `pthread_cond_timedwait_relative_np` there, the same path the other lyric-rt timed waits already take. The semaphore's condition variable is now created with the monotonic clock like the other lyric-rt condition variables. A semaphore with a timeout is enough; there is no separate condition type.
2. **`h2ClientNotifyOnCapacity(conn, wake: Semaphore)`** in `Std.HttpEngine.H2Client`: the connection posts `wake` whenever the room for new calls may have changed (a call ended, the peer's SETTINGS arrived, a GOAWAY began draining, the connection closed). The post is a hint; a woken caller re-checks. This is the event the pool was polling for.
3. **The pool waits for those events.** The queue head blocks on the pool's `wake` semaphore (registered on every connection it dials) for at most the call's remaining deadline or the failed-dial backoff, whichever is first, and drains stale credits before it re-checks so none is lost. Every other waiter blocks on its own semaphore, which the caller ahead of it posts on leaving, so a post that reaches the wrong waiter cannot be lost. `closeChannel` posts everything. The janitor waits on a close signal with its tick as the timeout, so a closed channel ends it at once. No `sleepMillis` is left in `lyric-grpc/src/client.l`.

## Not done

`H2Client`'s reader still reads with a `pollIntervalMs` deadline (50 ms by default) to enforce call deadlines and keepalive. A condition variable cannot remove that: the reader is blocked in a socket read, which only a read deadline or closing the socket interrupts. Removing the tick means giving the reader a read deadline of the earliest pending call deadline or next keepalive instant, and waking it when a call with an earlier deadline starts; that is a separate change (D1508).

## Verification

`http_server_host_tests.l` (`semWaitFor` takes a posted credit, times out after the interval and not long after, a zero or negative timeout is a try, and a post from another thread ends the wait long before the timeout) on dotnet, the JVM and native; the lyric-rt C test covers the timed wait; `http_h2client_tests.l` checks that a call ending and a closing connection each post the registered semaphore; `client_h2_tests.l` checks that a call queued behind a one-stream connection starts within 300 ms of the stream freeing (a guard against a lost wake: the wait has no poll to fall back on) and that `closeChannel` ends calls queued for a stream. The existing gRPC, H2Client and H2 fuzz suites pass on all three targets.
