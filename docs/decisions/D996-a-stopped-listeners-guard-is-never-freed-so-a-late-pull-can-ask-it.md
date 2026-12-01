# D996 - A stopped listener's guard is never freed, so a late pull or stop can still ask it

**Status:** accepted, implemented in `Std.HttpServer` (#9349, #9351)

## Decision

`http_server_stop_tests.l` case 5 ("a puller parked in tryNextContext is woken by stop (#6802)") failed intermittently on linux-arm64 and macOS in CI (`lyric panic at lyric_posix.c:479: pthread_mutex_unlock failed`, exit 134, 8 later cases not run; seen on 2026-11-26, 2026-11-28 and 2026-11-30; every run passed on re-run, which is why it only shows in attempt-1 logs). Half of that case's rounds start a puller and call `stopListener` with no sleep, so the pull begins at the instant the stop is releasing the listener.

That is the stop/pull race recorded in #9349. `tryNextContext` and `stopListener` began with a bare read of `l.released` and then locked `l.guard`; on native `releaseListener` freed that mutex right after setting `released`, so a call that read `false` just before could lock a destroyed mutex. Widening the window with a 40 ms sleep between the check and the lock reproduces it on x86 as `pthread_mutex_lock failed` (it did not reproduce in 150 unmodified runs, and the aarch64 and macOS libcs fail differently on a destroyed mutex, hence `unlock`). #9351 is the same failure: case 1 there was the first case of the file and ran in a sequential batch.

Nothing the language offers can tell the thread that frees `guard` that no later call will arrive, and an atomic registration counter needs an object that outlives the listener, which on native means a module-level mutex (not supported: N0007, #5977) or a new atomic in all three `Std.HttpServerHost` kernels. The fix instead removes the thing that was freed:

- `releaseListener` no longer calls `releaseMutex(l.guard)`. `guard` stays allocated, so any caller, however late, can lock it.
- `released` is only read and written under `guard`. `tryNextContext` registers (`waitingPullers`) and checks `released` in the same hold of the lock, so a puller either sees the listener released and returns `None`, or is counted before the availability semaphore can be freed. `stopListener` takes `guard` first and treats `stopping` (set before `released`) as its idempotency check.
- The cost is one small mutex left allocated per stopped listener on native (dotnet and the JVM already freed nothing). The availability semaphore, the connection semaphores, the TLS state and the socket are still freed.

The documented limitation on `stopListener` ("a thread must not start a pull at the very moment another thread's stop is returning") is removed.

## Tests

`http_server_stop_tests.l`: forty rounds that start four pullers and three more `stopListener` calls with no sleep before the main stop, so each lands before, during or after the release; every puller must get `None` and every stop must return. 14 of 14 on native, dotnet and the JVM.
