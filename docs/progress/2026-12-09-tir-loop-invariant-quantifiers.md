# Typed IR: a loop invariant is checked without its quantified conjuncts (docs/70 phase 4b part 14, D1271)

`Lyric.Tir.Loops` drops the quantified conjuncts of a loop's `invariant:` expression as `Lyric.Tir.Contracts` does for every other clause, so a `forall` or `exists` conjunct (no runtime meaning, docs/08 section 6.3) no longer reaches the code generators (D1271). On the JVM it removes the one "expression XExists" fallback of the self-tests; the pass is shared, so MSIL and native see the same expression.

Fixture: `scripts/ci/jvm-via-tir/loopquantifier.l` (2 of 2 from TIR).
