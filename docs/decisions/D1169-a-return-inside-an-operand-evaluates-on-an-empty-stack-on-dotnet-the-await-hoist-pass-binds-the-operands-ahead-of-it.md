# D1169: a `return` inside an operand evaluates on an empty stack on dotnet: the hoist pass binds the operands ahead of it (docs/70 phase 4c, part 10, slice 1)

**Status:** accepted; implemented. Extends D504 and D1122 (the await and `try` hoisting of `Lyric.Tir.AwaitHoist`, unchanged for the other backends).

## Context

The MSIL lowering from TIR refused a function in which a `return` (the `?` operator's early exit) sat inside an operand that has operands ahead of it (`f(a, g()?)`, `a + b?`, an interpolation part, an element assignment): `ret`, and the `leave` to the epilogue inside a protected region, are invalid IL with the earlier operands still on the evaluation stack. The census of the dotnet CI corpus counted 16 such functions (`PropagateHoistSelfTest`), all falling back to the AST path with `a return while operands are on the evaluation stack`. `Lyric.Tir.AwaitHoist` already solves the same problem for `await` and `try` expressions: it binds each operand up to and including the one that needs an empty stack to a fresh local ahead of the statement.

## Decision

`Lyric.Tir.AwaitHoist` gains a `returns` switch (`hoistAwaitsReturnsBundle`, `Lyric.Pipeline.pipeHoistAwaitsReturnsTir`): a block holding a `return` statement counts, like a block holding a `try`, as an operand that needs an empty stack. The MSIL bridge runs this pass instead of `pipeHoistAwaitsTir`; the JVM keeps `pipeHoistTriesTir` (its `return` is legal with operands on the stack) and native is unchanged. A function body that is a block is normalised in place rather than wrapped in a further block. The lowering's own refusal stays as the guard for any position the pass does not reach.

## Verification

`msil-via-tir-e2e.sh` (`propagate_operand` now lowers every function), the census of `PropagateHoistSelfTest`, `tir_await_hoist_self_test`.
