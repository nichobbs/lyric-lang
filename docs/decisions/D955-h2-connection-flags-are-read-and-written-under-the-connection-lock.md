# D955 - An h2 connection's closed flag is read and written under the connection lock

**Status:** accepted, implemented in `Std.HttpEngine.H2Client` and `Std.HttpServer` (#9443)

## Decision

`http_client_h2_native_tests.l` "sends from several threads each get their own response over h2" crashed with SIGSEGV now and then on `--target native`. It was reproduced as data races, not as a crash, by linking the test's LLVM IR with a ThreadSanitizer `lyric_rt` (`LYRIC_KEEP_LL=1`, `make -C lyric-rt BUILD=build-thread-h2 CFLAGS="-fsanitize=thread ..." CC=clang`). Three distinct races:

1. **The test itself.** The four spawned tasks all called `results.add(text)` on one `List`. A `List` is not synchronized, so concurrent `lyric_list_push` calls raced inside `list_grow`'s `realloc`, a use after free that is the crash. The adds now run under a `Mutex`; the test's assertions and bounds are unchanged.
2. **`H2Client`.** The reader loop's stop check (`h2cIsClosed`) read `conn.status` without the connection guard while `h2cTeardown` wrote it under it. The reader now reads it under the guard (`h2cIsClosedLocked`).
3. **`Std.HttpServer`.** `H2Link.closed` was written by `h2Teardown` on the connection task and read bare by handler threads in `h2Notify` and by the drain watchdog. `h2Notify`'s enqueue-then-check protocol (the enqueue is under the link guard, the check came after) relied on the bare read observing a concurrent teardown, which only a sequentially consistent read guarantees; on a weakly ordered CPU (aarch64) it does not. Both sides now go through the link's reentrant guard (`linkIsClosed`, `linkMarkClosed`).

No new locks are introduced: the guards are the ones the connection and link already own, and both are reentrant.

## Tests

The existing test is the pin: it now runs ThreadSanitizer-clean (eight runs of the test alone; the redirect, deadline, cancel and plain GET tests three runs each). Nothing in `lyric test` itself can detect a data race, so the TSan recipe is recorded in the progress entry.
