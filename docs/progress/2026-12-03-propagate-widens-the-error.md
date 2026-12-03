# `?` whose error type widens lowers on TIR (D1007)

`Lyric.Tir.Propagate` left `XPropagate` when the operand's error type was not equal to the function's but widens to it (`Result[Int, Int]` operand, `Result[Int, Long]` function), so the native lowering kept those functions on the AST path. The failure is now rebuilt with the error converted by `widenKind`. Covered by `tir_propagate_self_test.l`.
