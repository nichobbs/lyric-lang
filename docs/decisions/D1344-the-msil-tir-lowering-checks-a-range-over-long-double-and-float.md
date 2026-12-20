# D1344: the MSIL TIR lowering checks a range over `Long`, `Double` and `Float` (docs/70 phase 4c part 17)

**Status:** accepted; implemented. Extends D1254 and D1285 (the range check as a `CvRangeCheck` node), D1305 (operators on a range-typed operand), D1327 and D1335 (floating bounds in the typed IR).

## Problem

The MSIL lowering knew a range type only over `Int`: `msilTyOf` and `primOf` refused `Long range ...`, `Double range 0.0 ..= 1.0` and `Float range ...`, and `lowerRangeCheckAs` refused their checks ("a range check on Double"), so every function holding a local of such a type stayed on the AST path (#9923, "refined `Long` and `Double`"). The bounds are in the typed IR since D1327 (`loF`, `hiF`), and the integer bounds were always there.

## Decision

A refined `Long`, `Double` or `Float` has the type of its underlying type. `lowerRangeCheckAs` checks a `Long` against its integer bounds with 64-bit constants (`ldc.i8`, `clt`/`cgt`). A floating range is checked with the ordered `cgt`, `clt` and `ceq` (`emitFloatRangeBounds`): the AST path tests `v >= lo and v <= hi`, false for a NaN, so every comparison is false for a NaN and a NaN falls to the panic. A `Float` is compared in binary32 against the bound rounded to binary32. The panic text is the AST path's, `RangeViolated: <subject> must be in Double range 0.0 ..= 1.0`; a bound prints as the folded value with `.0` kept for an integral one (`floatBoundText`), so a bound written other than as `toString` of its value (`1e3`) prints differently from the AST path, as on the JVM (D1327). A function with a refined parameter or result, or a compound assignment to a refined place, stays on the AST path as it does for `Int` (`refinedHazard`).

## Verification

`scripts/ci/msil-via-tir/refined_numeric.l` (6 of 6 from TIR; output and the first line of the panic identical to the AST build: `Long` and `Double` and `Float` locals, a negative `Long` bound, an exclusive `Double` upper bound; the last call violates a `Double` range).
