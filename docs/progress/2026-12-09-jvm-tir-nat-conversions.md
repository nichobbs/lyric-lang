# JVM on TIR: conversions to and from `Nat`, `toString` of a `Unit` (docs/70 phase 4b part 14, D1269)

`.toNat()` (checked, on `Int`, `Long`, `Double`, `Float`, `Byte`, `Char`), `Nat.toInt`, `Nat.toLong` and `toString` of a `Unit` lower from TIR (D1269). `Double` ranges and `toString` of a `Never` keep their fallbacks.

Fixture: `scripts/ci/jvm-via-tir/natconv.l` (6 of 6 from TIR).
