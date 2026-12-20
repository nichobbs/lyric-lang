# Arithmetic on a range-typed operand is checked where it is assigned (docs/70 phase 3c part 14, D1281)

`c = c + 1` with `c: Int range 0 ..= 3` panics `RangeViolated` on the fourth increment from TIR on every target: the builder types the arithmetic as the underlying type so the existing `CvRangeCheck` applies at the assignment. Native, which is TIR-only, previously missed the check. Pinned by `scripts/ci/native-via-tir/rangearith.l` in the dotnet, JVM and native via-TIR e2e scripts.
