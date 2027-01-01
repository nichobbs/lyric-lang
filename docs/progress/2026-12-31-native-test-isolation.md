# Native `lyric test` isolates each test (#10573)

With `catch Bug` compiled natively (D1584), the synthesised test `main` wraps each test in it on `--target native`
too: a failing assertion is one `not ok` line and the later tests run. The runner still reports the test a binary
stopped in for what the recovery cannot catch (a panic in a scheduler task, a crash, an `exit`).

Because a test now runs inside a recovery point, the forked child of native `assertPanics` drops the parent's
recovery records (`lyric-rt`): without that, a panic in the child returned into the test's handler and the child
exited with status 1 instead of reporting the panic.
