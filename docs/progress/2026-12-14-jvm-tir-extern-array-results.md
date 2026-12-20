# JVM: extern-interface members that return an array lower from the typed IR (docs/70 phase 4b part 22, D1422)

The body returns the Lyric slice and every way out converts it to the host's `byte[]` or `T[]`. The primitive-array parameter and the host builtin shapes of #10051 remain. Verified by `scripts/ci/jvm-via-tir/externarrays.l`.
