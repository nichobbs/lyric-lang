# D1305: a comparison on an operand of an integer range type lowers from TIR; arithmetic on a lambda's range-typed parameter does not yet (docs/70 phase 4b part 15)

**Status:** accepted; implemented. Extends D1267 and D1281 (the builder checks arithmetic on a range-typed operand where it is assigned).

## Problem

The census of main's latest green push run (`range_refinement_self_test.l`: 8 functions, `Grpc.serverConfigProblem`) still names `an operator on Int range 0 ..= 3` and `an operator on Int range 1 ..= 65535`. D1281 made the builder type arithmetic on a range-typed operand as the underlying type, so `a + b` lowers; a comparison (`c == 0`, `c > 1`) still reached `primOf` with the operand's own `TRefined` type, which refused it.

## Decision

`lowerBinary` takes the operands of a **comparison** of an `Int`, `Long`, `UInt` or `ULong` range type as the underlying integers: the result is a `Bool`, so no range is left to check. A `Double` range stays refused (the type carries no float bounds, 3c part 14's builder gap).

Arithmetic on such an operand keeps refusing. Peeling it too lowered `{ k: Int range 0 ..= 3 -> k * 2 }` from TIR, and `range_refinement_self_test` ("an argument through a function value is checked") then failed with `RangeViolated`: the checker gives the lambda's inferred result the range type of `k`, the builder's D1281 typing covers an assignment but not a lambda's inferred return, so the result 4 was checked against `0 ..= 3`, which the AST path never does. That is a builder gap (an inferred lambda result of arithmetic on a range-typed parameter should be the underlying type), reported to 3c part 14 with the repro; the function stays on the AST path until it lands.

## Verification

`scripts/ci/jvm-via-tir/rangecmp.l`: 5 of 5 functions from TIR (3 of 5 before); `range_refinement_self_test` passes on the JVM with the TIR lowering on (21 of 21).
