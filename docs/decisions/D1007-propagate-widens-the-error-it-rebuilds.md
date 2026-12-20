# D1007 - `?` rebuilds the failure with the error widened to the function's

**Status:** accepted, implemented in `Lyric.Tir.Propagate` (docs/70 phase 3c; reported by 4a part 19, #8613)

## Decision

`val a = call()?` where the operand is a `Result[T, Int]` and the function returns `Result[U, Long]` is accepted by the checker: the error type widens to the function's. `Lyric.Tir.Propagate` lowered a `?` only when the operand's and the function's error types were equal, and otherwise left `XPropagate` in the TIR, which the native lowering counted as a fallback (the 4 `expression XPropagate` entries of the strict census: `errWidens`, `callErrWidens`, `nestedErrWidens` of `propagate_ctor_operand_self_test.l`, `widensError` of `propagate_never_value_self_test.l`).

The pass now rebuilds the failure as `Err(error = <the bound error converted to the function's error type>)`, with the conversion `Lyric.Tir.Build.widenKind` gives (the language's implicit numeric widening, docs/01 4.1; made `pub` for this). An operand whose error type neither equals nor widens to the function's keeps the old behaviour: it is left as written and reported (the checker rejects it).

## Tests

`tir_propagate_self_test.l`: a `Result[Int, Int]` operand in a `Result[Int, Long]` function lowers and verifies with the error converted; a narrowing `Result[Int, Long]` operand in a `Result[Int, Int]` function is not lowered silently.
