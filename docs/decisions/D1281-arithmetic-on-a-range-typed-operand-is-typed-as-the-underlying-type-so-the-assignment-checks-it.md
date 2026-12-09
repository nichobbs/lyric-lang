# D1281: arithmetic on a range-typed operand is typed as the underlying type, so the assignment checks it (docs/70 phase 3c part 14)

**Status:** accepted; implemented. Extends D1254 (range checks from TIR).

## Context

The checker types `c + 1` with `c: Int range 0 ..= 3` as the range type. `Tir.Build` then found no conversion between the sum and a range-typed `var`, binding, return or argument, and inserted no `CvRangeCheck`, where the AST path checks every assignment: `c = c + 1` in a loop never panicked from TIR. Native is TIR-only (its lowering checks only compound assignments itself), so the check was missing there today; the JVM and MSIL kept such operators on the AST path.

## Decision

1. In `buildExpr`, an arithmetic intrinsic (`+ - * / %`) with a range-typed operand reads each operand at its underlying type (`CvUnrefine`) and has the underlying result type; negation likewise (`isArithIntrinsic`, `unrefineOperand`, `underlyingOfRefined`). The coercion at the assignment, return or argument is then the existing `CvRangeCheck`.
2. A local bound by an unannotated `val d = c + n` holds the underlying type, as on the AST path (which checks annotated and assigned places only), and a read of it, which the checker types as the range, is at the type the local holds.
3. Comparisons are unchanged.

## Verification

`scripts/ci/native-via-tir/rangearith.l`: `countTo(3)` is 3, an unannotated sum of 11 and a negation are not checked, `countTo(4)` panics with `RangeViolated` on the fourth increment. Run on dotnet and the JVM (both lowerings, same output and message) and native (all four functions from TIR) from the three via-TIR e2e scripts. MSIL's TIR lowering still refuses an assignment to a refined place; the script pins it as an expected fallback (4c).
