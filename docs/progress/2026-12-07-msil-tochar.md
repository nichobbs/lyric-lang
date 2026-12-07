# MSIL via-TIR: `.toChar()` lowers from TIR

docs/70 phase 4c, part 10, slice 4.

- `Int.toChar`, `Long.toChar`, `Double.toChar`, `Float.toChar`, `Byte.toChar` and `Char.toChar` lower from TIR (`lowerToChar` in `msil/tir_lower.l`), mirroring the AST lowering's `emitCheckedToCharMsil`: a `Byte` or `Char` is `conv.u2`; the others are range-checked (a `Double` is truncated toward zero, NaN fails) and then surrogate-checked, throwing `OverflowException` with the shared `toCharRangeMessage()`. The two tokens it needs (`overflowCtor`, `toCharRangeMsg`) are defaulted fields of `TirTokens` filled by `tirEnvMsil`. The census counted 11 functions with the builtin `Int.toChar` or `Byte.toChar` as a fallback. Fixture `scripts/ci/msil-via-tir/tochar.l` (identical on both lowerings, the last call faults).
