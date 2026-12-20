# D1110: the TIR contract pass checks a clause without its quantified conjuncts

Status: accepted (docs/70 phase 4a, #8613; matches `Lyric.ContractElaborator`, #7228).

## Context

`forall` and `exists` have no runtime meaning (docs/08). The AST elaborator (`runtimeCheckableConjuncts`) splits a `requires:` or `ensures:` clause into its top-level `and` conjuncts, drops each conjunct that contains a quantifier (W0002 reports it) and asserts the rest, or `true` when none is left. `Lyric.Tir.Contracts.elaborateFn` asserted the whole clause, so a function whose clause holds a quantifier (`Std.Buffer.view`, `toSlice`, `filled`) could not be lowered once the AST path no longer stood behind it, and asserting a quantifier expression is not meaningful on any backend.

## Decision

`Lyric.Tir.Contracts` applies the same rule before it builds the asserts: each top-level `and` (`ShAnd`) conjunct containing an `XForall` or `XExists` anywhere in it is dropped, the rest are re-joined with `and`, and a clause with no checkable conjunct becomes `true`. The clauses stay on the declaration unchanged for the verifier. The rule applies to `requires:` and to `ensures:`, on every backend that consumes the elaborated TIR.

## Consequences

The runtime check of a clause with a quantifier is the same on the AST and TIR paths. Older stage bundles keep asserting the whole clause until rebuilt.
