# D1505 - lyric-ws: one persistent writer task per connection on the JVM and native, a task per burst on dotnet (#9368)

**Status:** accepted. Amends D792 item 1 (the drain task started per burst).

## Context

D792 gave every connection a bounded outbound queue written by a drain task that `enqueueFrame` started when the queue went from empty to non-empty and that ended when the queue emptied. Each burst of sends therefore started a task. On native a task is a detached pthread, so a broadcast to N connections created N pthreads, and the next broadcast created them again (#9368: `ws_prims` had no condition variable to park a persistent writer on).

## Decision

1. **A persistent writer where a task per burst costs a thread.** On the JVM and native each connection runs one `writerLoop` task for its life. It parks on a `Std.HttpServerHost` semaphore (`ConnState.wake`), drains the queue when `enqueueFrame` posts it, and parks again. No new per-target primitive was needed: the semaphore is the cross-target seam of D786 (`newSem`, `semWait`, `semPost`, `releaseSem`), already implemented for dotnet, the JVM and native, so the shared `ws_kernel.l` carries the whole mechanism. `enqueueFrame` posts only on the empty-to-non-empty transition, so at most one wake is pending, and `draining` keeps its meaning (a frame is queued or being written), so `waitDrained` and the slow-consumer logic of D792 are unchanged.
2. **Teardown.** `finishConnection` waits for the queue to drain (`waitDrained`), sets `writerStop`, posts `wake`, waits for `writerDone`, then releases both semaphores before it releases the connection's lock and socket. The writer is the last user of the shared state: it posts `writerDone` as its final action.
3. **dotnet keeps a threadpool task per burst.** `Ws.Kernel.Net.persistentWriter()` is a per-target primitive: `true` in `_kernel/jvm/ws_prims.l` and `_kernel/native/ws_prims.l`, `false` in `_kernel/net/ws_prims.l`. On dotnet the persistent writer was measured and is slower: waking 1000 parked pool threads one after another in a broadcast (a futex wake each) put 7 ms on the median delivery latency, and the third blocked pool thread per connection raised the thread count with it. A pool work item is cheaper than a wake. The behaviour is the same on every target (one writer at a time, frames in order, the same bounds and timeouts); only how the writer is scheduled differs.

## Measurements

B7 (`benchmarks/http_server/ws_server.l`, `ws_clients.l`), 1000 clients, 1 KiB at 10 Hz, 4 cores, the server and the JVM client fleet on one machine, two runs each (p50 / p99 / max, ms):

| | task per burst (D792) | persistent writer |
|---|---|---|
| dotnet | 7 / 14 / 44 and 7 / 18 / 73 | 17 / 40 / 99 and 17 / 43 / 132 (so dotnet does not use it) |
| JVM | 7 / 130 / 268 and 7 / 87 / 264 | 7 / 23 / 217 and 8 / 95 / 243 (equal within the noise) |

With `persistentWriter()` false on dotnet the run is back at 7 / 15 / 88 and 7 / 15 / 142. The slow-consumer scenario (50 clients and 2 that never read, 60 000-byte frames, JVM) is unchanged: 9950 messages either way, worst `broadcast` call 11 ms. Native has no B7 harness (the fleet is JVM-only, and `ws_server.l` does not build for native), so a timing test stood in: 100 connections, 300 single-frame broadcasts a millisecond apart, all received: 1032 to 1267 ms with a pthread per burst, 489 to 563 ms with the persistent writer (about 300 ms of that is the pacing). The same test on dotnet and the JVM showed no difference at 100 connections.

## Verification

`tests/ws_hardening_tests.l` gained two tests that run on every target: replies sent one at a time (each its own burst, so the writer parks and wakes 300 times) arrive in order, and 60 connections each echo, then answer a Close handshake with a frame in flight, after which every connection and writer has ended (the registry is empty and `onClose` ran for each). A writer that is never stopped, or a stop that is never acknowledged, fails the second by hanging the teardown. `lyric-ws` suites: dotnet, JVM and native all pass.
