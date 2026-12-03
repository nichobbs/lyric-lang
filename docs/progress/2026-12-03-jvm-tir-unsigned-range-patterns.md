# JVM TIR orders unsigned range patterns unsigned (D1054)

docs/70 phase 4b part 6, #8613. A range pattern on a `UInt` or `ULong` and the identity `toUInt`/`toULong` lower from TIR on the JVM. Covered by `scripts/ci/jvm-via-tir/unsignedrange.l`.
