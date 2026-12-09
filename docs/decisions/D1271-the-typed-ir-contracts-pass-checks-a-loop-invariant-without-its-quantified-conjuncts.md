# D1271 - The typed IR contracts pass checks a loop invariant without its quantified conjuncts

**Status:** shipped

Extends D-progress-986 (quantifiers are sound at runtime) and D1255.

`Lyric.Tir.Contracts` drops the quantified conjuncts of a `requires:`, `ensures:` and type or protected `invariant:` clause before it makes them asserts (`runtimeCheckable`, #7228): a `forall` or `exists` has no runtime meaning (docs/08 section 6.3). A loop's `invariant:` statement (`TsInvariant`) went through `cExpr` alone, so `invariant: i >= 0 and not (exists (k: Int) { k == i and k < 0 })` reached the code generators with its `XExists`, which none of them lowers: `loopWithQuantifiedInvariant` of `contract_quantifier_self_test.l` stayed on the AST path on the JVM ("expression XExists"), and would on MSIL and native too.

The pass now applies `runtimeCheckable` to a loop invariant's expression as it does to the other clauses: the quantified conjuncts are dropped and the rest is checked (`true` when nothing is left).

`scripts/ci/jvm-via-tir/loopquantifier.l` (2 of 2 from TIR; 1 of 2 before).
