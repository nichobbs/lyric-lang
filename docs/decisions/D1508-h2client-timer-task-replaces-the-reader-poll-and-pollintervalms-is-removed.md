# D1508 - `H2Client`: a timer task per connection replaces the reader's poll, and `pollIntervalMs` is removed (#9403)

**Status:** accepted. Amends D800 ("deadlines, keepalive and drain are the reader's job") and finishes what D1506 left open.

## Context

D800's reader blocked in `hostReadDeadline` for at most `pollIntervalMs` (50 ms by default) and ran `h2cTick` on every wake: call deadlines, keepalive and the drained-connection close all depended on that tick. Every connection woke 20 times a second to find nothing to do, and a deadline could fire up to one interval late. D1506 added `Std.HttpServerHost.semWaitFor`, which makes a timed wait possible, but the reader cannot use it: it is blocked in a socket read, which no semaphore can interrupt.

## Decision

1. **One timer task per connection** (`h2cTimerLoop`), started with the reader and ended by teardown. It sleeps with `semWaitFor(tickWake, ms)` until the earliest of the pending call deadlines and the keepalive instant (a PING is due once the connection has been idle for `keepAliveIntervalMs`, an unanswered one fails the connection after `keepAliveTimeoutMs`), or with no timeout when there is none. It then runs the existing `h2cTick`, so a deadline still ends in RST_STREAM CANCEL and one terminal `H2FailDeadlineExceeded`, whether or not the consumer is reading. Enforcement stays on the connection, not on the caller thread: a streaming caller that is not blocked on its mailbox still has its deadline fire.
2. **The reader only reads.** It reads with a bound of one hour (`idleReadBoundMs`) and reads again when it passes; nothing runs on that expiry. The bound exists to keep the receive timeout an `Int` number of milliseconds on every target, and a read with nothing to wait for is not a wake-up. With keepalive off and no deadline nothing wakes either task.
3. **How the timer is woken** (the semaphore `tickWake`, posted by whoever makes its next instant earlier): `h2StartCall` when the new call's deadline is before the instant the timer armed (`armedNanos`, kept under the connection guard, 0 when the timer waits with no timeout) or when keepalive now applies (the first call on a connection that pings only while calls are in flight); a PING answer; the last call of a draining connection ending (the timer closes it); a teardown (the timer exits). A post the timer did not need costs one pass. The timer recomputes the next instant under the guard at the top of every pass, so a call registered after it computed but before it waited is never missed: its post is a credit on the semaphore.
4. **One guard.** `h2cTick`, the reader's frame handling, `h2StartCall`, `h2Cancel` and teardown all take `conn.guard` for every read and write of the call table, the HTTP/2 state machine, `status`, `lastReceiveNanos`, `pingSentNanos` and `armedNanos`; `tickWake` and `timerDone` are semaphores. A deadline expiring while a response arrives for the same stream is decided by whichever takes the guard first: `h2cFinishCall` is a no-op on a call already finished, so there is one terminal event and the stream is removed from the table once.
5. **Teardown joins the timer.** `h2Close` waits for the reader and then for the timer (`timerDone`), so no task outlives the connection; a timer or reader that fails to start, or panics, tears the connection down and posts its own completion.
6. **`pollIntervalMs` is removed** from `H2ClientOptions` (a breaking change to an `@experimental` record, as the owner's standing rule asks): it had no meaning left. Callers in `lyric-grpc/src/client.l` and the native `Std.Http` driver (`_kernel_native/http_host.l`) and the tests are updated; nothing else set it.
7. **wasm32.** `H2Client` needs threads (a reader task, a timer task, `Std.TcpHost`) and is not supported on the single-threaded wasm32 profile before or after this change.

## Cost

One more task per connection (a virtual thread on the JVM, a pool thread on dotnet, a pthread on native), against a wake-up per connection per 50 ms before. A gRPC channel has one to a few connections.

## Verification

`http_h2client_tests.l` on dotnet, the JVM and native: a deadline frees its stream while no consumer reads (a streaming response with data pending), 24 rounds of a deadline racing the response give each call exactly one outcome and leave no stream in flight, an idle connection with keepalive off and no deadline outlives a 200 ms write timeout by four times and still serves a call, closing a connection with a pending 60 s deadline returns at once (it joins the timer), and the existing deadline, cancel, keepalive and GOAWAY tests. `http_h2fuzz_tests.l`, `http_h2conn_client_tests.l`, the `Std.Http` h2 suites, the lyric-grpc suites (dotnet, JVM, native client) pass unchanged.
