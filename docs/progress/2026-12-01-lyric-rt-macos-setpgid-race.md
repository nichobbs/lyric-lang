# lyric-rt: piped and captured spawns no longer fail intermittently on macOS (#9583)

Root cause: on macOS arm64 the child's `setpgid(0, 0)` intermittently fails with EPERM while the parent's own `setpgid(pid, pid)` is in flight. The child then did a bare `_exit(126)`, which only closed the exec-failure pipe; the parent read EOF (the success signal) and returned a handle to an already dead child, so `lyric_process_piped_is_alive` was 0, writes and reads failed, and the test dereferenced the NULL line. `lyric_process_run` (the capture spawn) shared both flaws and failed the same way (exit 127 in the loop).

Fixed in `lyric-rt/src/lyric_process.c`: the child ignores a `setpgid` failure (the parent makes the same call, and the kill paths already fall back to the direct pid), and every other failure between fork and exec is reported through the exec-failure pipe with its errno (`child_fail`), so it is a spawn failure instead of a dead "successful" child. `lyric_rt_test.c`'s piped tests use `REQUIRE`/`REQUIRE_SPAWNED`, which stop the test at the first failed check and name the spawn errno; no bound or assertion was loosened.

Verified by looping the unit tests on a macOS 26 arm64 runner: before the fix 2 failures in about 300 runs (spawn errno 1, EPERM); after it 0 in 400 sequential and 0 in 480 runs under parallel load.
