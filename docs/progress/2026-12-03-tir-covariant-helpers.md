# Covariant conversions on TIR (docs/70 phase 3c, D1037)

The TIR is built from the file with its covariant sites passed through the `__lyric_cov_*` helpers (dotnet and native), so native lowers a host `List` or recursive union conversion from TIR: `covariant_conversion_self_test.l` 36 of 38 -> 46 of 46. The JVM keeps its erased no-op conversion.
