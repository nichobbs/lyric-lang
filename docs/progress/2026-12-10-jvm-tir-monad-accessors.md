# JVM on TIR: `Result.value`, `Result.error` and `Option.value` (docs/70 phase 4b part 15, D1306)

The payload accessors of the builtin `Result` and `Option` lower from TIR as a cast to the case class and a read of its erased field. Pinned by `scripts/ci/jvm-via-tir/monadaccessors.l`: 5 of 5 functions from TIR, 2 of 5 before; clears three fallbacks of the compiler self-test census (`result_ensures_accessor_self_test`).
