# Native h2 client: the intermittent segfault was a data race on a shared List, and two flag races beside it (#9443)

"sends from several threads each get their own response over h2" crashed intermittently on `--target native`. 60 plain runs and 5 AddressSanitizer runs of the old test did not crash, so the cause was found with ThreadSanitizer instead (D955). It reported three races: the test's four spawned tasks adding to one unsynchronized `List` (`lyric_list_push` against `list_grow`'s `realloc`, the use after free), `H2Client`'s reader loop reading the connection status without the guard `h2cTeardown` writes it under, and `Std.HttpServer`'s `H2Link.closed` written at teardown and read bare by handler threads.

- The test guards its shared list with a `Mutex`; assertions unchanged.
- `H2Client` reads the stop flag under the connection guard; `Std.HttpServer` reads and writes `H2Link.closed` under the link guard.

## Reproducing

```sh
LYRIC_KEEP_LL=1 lyric test --target native lyric-stdlib/tests/http_client_h2_native_tests.l
make -C lyric-rt BUILD=build-thread-h2 CFLAGS="-O1 -g -std=c11 -fPIC -fsanitize=thread" CC=clang build-thread-h2/lyric_rt.a
sed -E 's/^(define .*\)) ?(#[0-9]+)? ?\{$/\1 \2 sanitize_thread {/' <test>.ll > <test>.tsan.ll
clang -O1 -g -fsanitize=thread -Wno-override-module <test>.tsan.ll lyric-rt/build-thread-h2/lyric_rt.a -lm -lpthread -ldl -o t_tsan
TSAN_OPTIONS="halt_on_error=0 exitcode=66" ./t_tsan
```

Before: every run of the single test reported 4 to 7 races. After: the single-test binary was clean in 8 of 8 runs, and the "https GET", "redirect", "deadline" and "cancelSource" tests (which exercise the reader loop and teardown) were each clean in 3 of 3. The whole file passes 10 of 10 as a plain native test; the whole file under ThreadSanitizer was not run to completion (the 1 MiB body tests are too slow under it).

Not shown here: an actual SIGSEGV (it did not reproduce locally in 60 plain and 5 AddressSanitizer runs of the old test), and the CI native job.
