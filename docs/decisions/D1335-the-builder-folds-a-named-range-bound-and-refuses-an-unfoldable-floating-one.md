# D1335: the builder folds a range bound written as a named constant and refuses a floating bound it cannot fold (docs/70 phase 4b part 17)

**Status:** accepted; implemented. Extends D1327 (floating range bounds) and D1285 (range checks as `CvRangeCheck` nodes).

## Problem

The checker records an inline range type's bounds with `exprLiteralLong`, so `Int range 0 ..= maxSteps` (a named constant) reaches the typed IR as `Int range 0 ..= MAX`: the upper bound is absent and the range check the builder writes does not enforce it. The AST path asserts the bound expression itself, so the omission showed only where a function moved from the AST path to TIR. D1327 moved `range_refinement_self_test`'s `Bounded` record (`n: Int range 0 ..= maxSteps`, `p: Double range 0.0 ..= 1.0`) onto TIR through its `Double` field, and its case `a named bound is folded` (`Bounded(n = ten(), ...)` must panic) then failed on the JVM (`compiler-self-tests-jvm-b`).

## Decision

`Lyric.Tir.Build.refinedTy` reads the bounds as written: a bound the checker left absent is folded with the checker's `tryFoldInt` (named constants and constant arithmetic), and a floating bound that is not a literal (a named `Double` constant, an expression) fails the type conversion with an I0002 message, so the function keeps the AST path, which asserts the expression, instead of lowering with the check dropped. A bound that is absent in the source stays absent.

## Verification

`tir_build_self_test` (`Int range 0 ..= maxSteps` builds as `Int range 0 ..= 3`), and `range_refinement_self_test` on `--target jvm`.
