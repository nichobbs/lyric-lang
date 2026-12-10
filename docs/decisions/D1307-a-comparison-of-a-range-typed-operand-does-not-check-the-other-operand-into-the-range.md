# D1307: a comparison of a range-typed operand does not check the other operand into the range (docs/70 phase 4b part 16)

**Status:** accepted; implemented. Extends D1281 (arithmetic on a range-typed operand has the underlying type) and D1285 (a lambda's inferred result is not range-checked).

## Problem

`f(two()) == 4` with `f = { k: Int range 0 ..= 3 -> k * 2 }` panicked `RangeViolated` when a backend lowered it from TIR (found when the JVM lowered comparisons on range-typed operands, D1305), while the AST path prints `true`. `two()` is typed with the range, so the comparison's left operand is range-typed; `buildDeclaredBinary` converted the right operand (the literal `4`, an `Int`) to the left's type, a `CvRangeCheck` of `4` against `0 ..= 3`. The AST path never checks a comparison's operands.

## Decision

A comparison (`==`, `!=`, `<`, `<=`, `>`, `>=`) whose operands are primitives or integer range types of a primitive is built over the underlying values: both operands are read as their underlying types (`CvUnrefine`) and then unified to one numeric type, exactly as arithmetic is (D1281). The result is a `Bool`, so no range is left to check. The conversion into a range stays where a value is bound, assigned, passed or returned. The fix is in `Lyric.Tir.Build`, so MSIL, the JVM and native all see unrefined operands.

## Verification

`tir_build_self_test.l` ("a comparison of a range-typed operand does not check the other operand into the range"): the package builds, verifies, and no comparison holds a `CvRangeCheck`. `scripts/ci/jvm-via-tir/rangecmp.l` gains `throughLambda` (`f(two()) == 4`), which prints `true` from TIR and on the AST path.
