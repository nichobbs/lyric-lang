# Incremental-build benchmark (#10249)

Fixtures and baseline for `scripts/ci/incremental-build-benchmark.sh`.

- `single/`: one package, one file, ten functions with contracts. The edit rewrites the body of `edited()`.
- `multi/`: one package of eleven files (`part0.l` to `part9.l` and `main.l`). The edit rewrites `edited()` in `part9.l`.
- `baseline.txt`: wall times in milliseconds, one `target.scenario.key=value` per line, recorded by the script on the machine named in D1538. The nightly job (`.github/workflows/incremental-bench.yml`) runs `--check` against it and fails when a figure is more than 1.5 times its baseline. Hardware differs between machines: re-record the baseline from the job's `results.txt` artifact when the runner image changes, in a PR that says so.

`cold` is a clean build and run (no previous Lyric output; the native toolchain is loaded once beforehand by an untimed, logged `clang` link, so a fresh runner's first read of clang and LLVM from disk is not counted), `noop` a second run with nothing changed, `edit` the median of N runs from a one-literal edit to the program's output. When the compiler has an incremental mode, `edit` falls below `noop`'s cold counterpart; today the three are equal within noise, which is the finding (D1538).
