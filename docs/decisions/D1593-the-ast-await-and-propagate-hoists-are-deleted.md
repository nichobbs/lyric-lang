# D1593: the AST `?` and `await` hoists are deleted (docs/70 phase 3c)

**Status:** accepted; implemented. Follows D1592.

## Context

Function bodies are lowered from the typed IR, where `Lyric.Tir.Propagate` lowers `?` and `Lyric.Tir.AwaitHoist` hoists operands. The AST passes (`Lyric.Propagate`, `Lyric.AwaitHoist` and their shared `Lyric.HoistEngine`) still rewrote bodies no backend reads. Their one remaining duty was diagnostics: F0020, F0045 and F0046.

## Decision

- The three packages are deleted. `exprHasHoistHazard`, which the checker uses to type the operands the typed IR binds, moves to `Lyric.TypeChecker`.
- F0020 is reported by the type checker. F0045 and F0046 are reported by the mode check, beside V0012, from the checker's `asyncCallSites`.
- F0045 now fires only when the `?` operand (or a branch of an `if`, `match` or block operand) is a call the checker bound to an `async func`. It no longer fires for operands the old name-based heuristic could not prove safe.
- The checker's `propagateErrWidenings` table is deleted: `Lyric.Tir.Propagate` converts a widening error itself (D1007).
- Tests whose only subject was the AST rewrite are removed or rewritten: `propagate_self_test.l` checks the diagnostics through the checker and mode check, and `propagate_hoist_entry_polarity_self_test.l` is now a runtime test of `?` in a protected entry.
