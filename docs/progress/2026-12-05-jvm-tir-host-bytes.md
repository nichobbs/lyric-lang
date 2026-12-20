# JVM TIR lowers host calls with `byte[]` (D1116)

docs/70 phase 4b part 7, #8613. A `slice[Byte]` argument to a host method that takes a `byte[]`, and a `byte[]` result where the Lyric type is `slice[Byte]`, lower from TIR (`Std.ConsoleHost`'s `printStreamWriteBytes`, `baosWriteBytes`, `readChunk` and the like). Covered by `scripts/ci/jvm-via-tir/hostbytes.l`.
