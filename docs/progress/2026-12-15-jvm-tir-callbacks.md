# 2026-12-15: JVM via-TIR adapts closures to C callbacks (D1249)

docs/70 phase 4b, part 12, slice 5.

- D1249: a call of a C binding lowers `CvCallback` and `CvClosureAsPointer` arguments from TIR, keyed by (callee, argument index) from the enclosing call: the stub address of `__lyric_cbt_<binding>_<index>`, and a pin released after the call. `extern_callback_self_test.l` 3 of 13 to 13 of 13 functions lowered from TIR. The local JDK is 21, so the run against the C library is `scripts/ci/extern-callback-e2e.sh jvm` in CI.
