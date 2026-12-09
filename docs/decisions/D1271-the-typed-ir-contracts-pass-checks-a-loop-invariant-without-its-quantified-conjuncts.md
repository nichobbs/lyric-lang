# D1271 - The typed IR contracts pass checks a loop invariant without its quantified conjuncts

**Status:** shipped

Extends D-progress-986 (quantifiers are sound at runtime) and D1255.

`Lyric.Tir.Contracts` drops the quantified conjuncts of a `requires:`, `ensures:` and type or protected `invariant:` clause before it makes them asserts (`runtimeCheckable`, #7228): a `forall` or `exists` has no runtime meaning (docs/08 section 6.3). A loop's `invariant:` statement is lowered by `Lyric.Tir.Loops` (D510) into asserts at the loop head and exit, and that pass took the clause as written, so `invariant: i >= 0 and not (exists (k: Int) { k == i and k < 0 })` reached the code generators with its `XExists`, which none of them lowers: `loopWithQuantifiedInvariant` of `contract_quantifier_self_test.l` stayed on the AST path on the JVM ("expression XExists"), and would on MSIL and native too.

`dropQuantifiedConjuncts` (`Lyric.Tir.Walk`, moved from `Lyric.Tir.Contracts`, which now calls it through `runtimeCheckable`) drops the quantified conjuncts of an expression and gives the new nodes the caller's ids; `Lyric.Tir.Loops` applies it to each invariant clause, so the loop checks the rest (`true` when nothing is left). `Lyric.Tir.Contracts` also applies it to a `TsInvariant` it rewrites, so a loop inside a function with clauses is consistent.

`scripts/ci/jvm-via-tir/loopquantifier.l` (2 of 2 from TIR; 1 of 2 before).
