# JVM on TIR: `for` over a host class (docs/70 phase 4b part 15, D1303)

A `for` over a raw `ArrayList`, a `Path`, a `List` or a `Collection` of a host class lowers as the `Iterator` protocol with the element type the pattern binds. Pinned by `scripts/ci/jvm-via-tir/externiter.l`: 3 of 3 functions from TIR, 1 of 3 before; clears four fallbacks of the compiler self-test census (`extern_iter_jvm_self_test`, `auto_ffi_jvm_self_test`).
