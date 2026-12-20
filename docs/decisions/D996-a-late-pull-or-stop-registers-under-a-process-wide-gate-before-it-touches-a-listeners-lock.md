# D996 - A late pull or stop registers under a process-wide gate before it touches a listener's lock

**Status:** accepted, implemented in `Std.HttpServer`, `Std.HttpServerHost` (all three kernels) and `lyric-rt` (#9349, #9351)

## Decision

`http_server_stop_tests.l` case 5 ("a puller parked in tryNextContext is woken by stop (#6802)") failed intermittently on linux-arm64 and macOS in CI (`lyric panic at lyric_posix.c:479: pthread_mutex_unlock failed`, exit 134, 8 later cases not run; seen on 2026-11-26, 2026-11-28 and 2026-11-30; every run passed on re-run, which is why it only shows in attempt-1 logs). Half of that case's rounds start a puller and call `stopListener` with no sleep, so the pull begins at the instant the stop is releasing the listener.

That is the stop/pull race recorded in #9349. `tryNextContext` and `stopListener` began with a bare read of `l.released` and then locked `l.guard`; on native `releaseListener` freed that mutex right after setting `released`, so a call that read `false` just before could lock a destroyed mutex. Widening the window with a 40 ms sleep between the check and the lock reproduces it on x86 as `pthread_mutex_lock failed` (it did not reproduce in 150 unmodified runs; the aarch64 and macOS libcs fail differently on a destroyed mutex, hence `unlock`). #9351 is the same failure.

The check and the lock cannot be made safe while the lock is the thing being freed, so the question "is the listener still there" has to be asked of something that is never freed:

- `Std.HttpServerHost` gains `lifetimeGateLock` and `lifetimeGateUnlock`, one process-wide lock. dotnet and the JVM keep a module-level `Mutex`; native calls two new `lyric-rt` functions, `lyric_gate_lock` and `lyric_gate_unlock`, over a statically initialized `pthread_mutex_t` (an `SRWLOCK` on Windows, no-ops on single-threaded wasm32-wasi). Nothing creates or frees it, so there is no allocation to leak. (A module-level `Mutex` is not an option on native: non-literal module initializers are N0007, #5977.)
- `enterListener` reads `released` and raises `waitingPullers` under the gate (and, inside it, the guard). `releaseListener` sets `released` under the gate only when `waitingPullers` is zero, then frees the semaphore and the guard. So a caller either sees `released` and never touches the guard, or is counted before it can be freed. The gate is held only for these short, non-blocking sections; the order is always gate, then guard.
- `tryNextContext` registers once per pull; `stopListener` registers, then drops its registration in the same hold of the guard that reads `stopping`, so a second stop that races the first's release is safe too.

The documented limitation on `stopListener` ("a thread must not start a pull at the very moment another thread's stop is returning") is removed.

## Rejected: never freeing the guard

The first version of this change left `guard` allocated (no gate, no new runtime code). It fixed the race and passed the stop tests, and it failed CI: `llvm_http_server_self_test.l` compiles each of its programs with `-fsanitize=address` and requires exit 42, and LeakSanitizer reports the 104-byte mutex a stopped listener left behind, so 17 of its 18 cases failed. The listener's lifecycle has to stay leak-free, which is what the gate buys.

## Tests

`http_server_stop_tests.l`: forty rounds that start four pullers and three more `stopListener` calls with no sleep before the main stop, so each lands before, during or after the release; every puller must get `None` and every stop must return. `lyric_rt_test.c`: four threads increment a counter under the gate. A start, park, stop, join program built with `-fsanitize=address` exits 42 with no leak report, as on `main`.
