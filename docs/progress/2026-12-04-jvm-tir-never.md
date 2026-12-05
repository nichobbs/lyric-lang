# JVM TIR lowers `Never` results (D1114)

docs/70 phase 4b part 7, #8613. A function declared `: Never` and a local of that type lower from TIR with the `void` descriptor the code generator uses. Covered by `scripts/ci/jvm-via-tir/nevers.l`.
