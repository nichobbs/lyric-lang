# Std.HttpServer: a pull or stop that begins as stopListener returns no longer touches a freed guard (#9349, #9351)

The aarch64 and macOS `http_server_stop_tests.l` panic the coordinator asked about was found in the attempt-1 logs of re-run `Native platforms` runs (a failed attempt that passes on re-run leaves the run green, so it does not appear among failed runs): case 5 "a puller parked in tryNextContext is woken by stop (#6802)", `lyric panic at lyric_posix.c:479: pthread_mutex_unlock failed`, on linux-arm64 (2026-11-28) and macOS (2026-11-28, 2026-11-30). It is the stop/pull race of #9349, and #9351's one-off is the same failure (D956).

- `releaseListener` stops freeing `guard`; `released` is read and written under it; `tryNextContext` registers and checks `released` in one hold of the lock; `stopListener` no longer reads `released` bare.
- New case in `http_server_stop_tests.l`: pulls and extra stops that begin as the first stop returns (40 rounds).
- The `stopListener` doc no longer lists the stop-return instant as a forbidden moment.

## Verification

Installed toolchain with the stdlib from this tree. `http_server_stop_tests.l`: 14 of 14 on native (and 40 consecutive runs of the binary), dotnet and the JVM; `http_server_tests.l` 35 of 35 native. The race was reproduced only by inserting a 40 ms sleep between the old bare `released` check and the lock, which made case 5 panic with `pthread_mutex_lock failed`; it did not reproduce in 150 unmodified x86 runs, so the new case is a contract pin, and an aarch64 run is the real confirmation (not available here).
