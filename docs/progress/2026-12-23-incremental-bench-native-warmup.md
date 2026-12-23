# Incremental-build benchmark: native toolchain warm-up (#10326)

The nightly job measured `native.single.cold_ms` at 5816 ms against a 3783 ms baseline (gate 5674 ms).
It was not a compiler regression: every other native figure in that run was below its baseline, and
`native.single.cold` was 2343 to 3291 ms over repeated runs on a 4-core sandbox, including runs with the
toolchain's files dropped from the page cache. It is the job's first `clang` invocation, which on a fresh
runner also reads clang, LLVM and the linker from disk.

`scripts/ci/incremental-build-benchmark.sh` now links a trivial C program before the native scenarios,
outside every figure, and logs how long that took. Baseline and tolerance are unchanged.

| Run (hosted runner) | warm-up | `native.single.cold_ms` |
|---|---|---|
| 51158311164, without | none | 5816 |
| 51218116732, without | none | 4590 |
| 51220184181, with | 1766 | 3685 |

This is one run with the warm-up. The same run's `native.multi.cold_ms` was 2925 ms, so part of the first
scenario's extra cost remains.
