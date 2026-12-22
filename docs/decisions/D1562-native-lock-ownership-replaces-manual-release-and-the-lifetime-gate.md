# D1562 — Native lock ownership replaces manual release, holder counting and the lifetime gate

**Status:** shipped. Supersedes the lifetime gate of D996 and the holder counting of #10248; completes D1560 (#10311).

## Context

D1560 ties the malloc'd slot behind a native `Std.HttpServerHost.Mutex` or `Semaphore` to the object's life, so a lock is freed with its last reference. Several owners had been written for the opposite world, where the slot had to be freed by hand and every thread that might still reach it had to be counted first:

- `Grpc.Server` counted holders per call (`Call.holders`, `releaseCall`, an orphan sweep at connection end) and released the call semaphores by hand.
- `Std.HttpServer` counted the parties on an HTTP/2 link (`H2Link.refs`, `linkRetain`, `linkRelease`) and on a stream's credit semaphore (`H2Exchange.sides`), released the per-request `done` semaphore and the listener's locks, and kept a process-wide lifetime gate (D996, #9349, #6802) with a `released` flag and a count of parked pullers so that a late `tryNextContext` or `stopListener` never locked a freed lock.
- `Grpc.Client`, `lyric-ws` and `WorkerSet` released their own semaphores.

Every one of those mechanisms existed only to avoid a leak or a use after free that reference counting now rules out: a thread that can name the lock holds a reference to it.

## Decision

1. **Removed** `releaseMutex`, `releaseSem` and `releaseWorkerSet` from the three `Std.HttpServerHost` kernels (they were no-ops on dotnet and the JVM, and an optional early free on native), and `lifetimeGateLock` / `lifetimeGateUnlock` with the module-level gate. The native `Mutex` and `Semaphore` keep their `@nativeDtor`; their handle is no longer mutable.
2. **`Std.HttpServer`**: no `refs`, `linkRetain`, `linkRelease`, `sides` or per-request release; the exchange keeps `handlerDone` (a second completion is ignored) as `exchangeHandlerDone`. `HttpListener` has no `waitingPullers` or `released`. A late `tryNextContext` still returns `None` and a second `stopListener` still returns, because the stop leaves one credit on `available` that each woken puller passes on, and `stopping` is read under the lock. `releaseListener` closes the socket and the TLS state and nothing else.
3. **`Grpc.Server`, `Grpc.Client`, `lyric-ws`**: the holder counting, the orphan sweep and every explicit release are gone.
4. **The C runtime keeps `lyric_gate_lock` and `lyric_gate_unlock`**: `lyric_guarded_call` (D1509) and its tests use them. Only the Lyric side of the gate is removed.
5. No public API of a package changed: the removed functions were seam internals, and no ecosystem package called them.

## Verification

- `http_server_host_tests`, `http_server_stop_tests` (including the stop and late-pull cases of #6802 and #9349), `http_server_tests` and `http_h2client_tests` on dotnet, the JVM and native.
- `lyric-grpc` and `lyric-ws` on native (and `lyric-grpc` on dotnet and the JVM); `llvm_ffi_self_test.l` keeps its AddressSanitizer cases for freeing with the last reference and for a task that outlives the frame that made its lock (the early-release half is gone with the function).
- The native `lyric-grpc` suites relinked with `-fsanitize=address` and every generated function marked `sanitize_address`: no memory error, and no leak other than the `runGuarded` handler-panic leak of D1509.
