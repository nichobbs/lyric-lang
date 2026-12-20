# Native: array-typed generic instances are found by name and a Byte array index lowers from TIR (D1068)

Docs/70 phase 4a part 20. The AST specialiser's copies `ident__ArrV4_Int` and `ident__ArrV3_Byte` no longer count as AST-path functions, and a `Byte` index of an array is range checked from TIR. See `docs/decisions/D1068-*.md`.

Verified: the native sweep (all test files and e2e scripts); `LYRIC_NATIVE_TIR_TRACE=1` census 37 AST-path functions, none in `fixed_array_self_test.l`.
