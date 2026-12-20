# MSIL via-TIR: a `return` inside an operand lowers from TIR (D1169)

docs/70 phase 4c, part 10, slice 2.

- D1169: `Lyric.Tir.AwaitHoist` gets a `returns` switch (`hoistAwaitsReturnsBundle`, `Lyric.Pipeline.pipeHoistAwaitsReturnsTir`); the MSIL bridge runs it, so a `?` early exit inside an operand with operands ahead of it (`f(a, g()?)`, `a + b?`, interpolation parts, element and field assignment, `while` conditions) binds those operands to locals first and the `ret` or `leave` to the epilogue sees an empty stack. The JVM and native passes are unchanged. `PropagateHoistSelfTest`: 89 of 90 functions lower from TIR (the remaining one is `a loop invariant`), 42 of 42 tests pass on both lowerings. Fixture `propagate_operand` lowers all four functions (it counted a fallback before).
