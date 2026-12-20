# D1305: a comparison on an operand of an integer range type lowers from TIR; arithmetic on a lambda's range-typed parameter does not yet (docs/70 phase 4b part 16)

**Status:** accepted; implemented. Extends D1267 and D1281 (the builder checks arithmetic on a range-typed operand where it is assigned).

## Problem

The census of main's latest green push run (`range_refinement_self_test.l`: 8 functions, `Grpc.serverConfigProblem`) still names `an operator on Int range 0 ..= 3` and `an operator on Int range 1 ..= 65535`. D1281 made the builder type arithmetic on a range-typed operand as the underlying type, so `a + b` lowers; a comparison (`c == 0`, `c > 1`) still reached `primOf` with the operand's own `TRefined` type, which refused it.

## Decision

`lowerBinary` takes the operands of a **comparison** of an `Int`, `Long`, `UInt` or `ULong` range type as the underlying integers: the result is a `Bool`, so no range is left to check. A `Double` range stays refused (the type carries no float bounds, 3c part 14's builder gap).

Arithmetic needs no peeling in the lowering: the builder types it as the underlying integer since D1281. A first attempt that peeled operands of every operator failed `range_refinement_self_test` ("an argument through a function value is checked") with `RangeViolated`; that was the builder converting the other operand of `f(two()) == 4` into the range, fixed in `Lyric.Tir.Build` by D1307, not a lowering matter.

## Verification

`scripts/ci/jvm-via-tir/rangecmp.l`: 7 of 7 functions from TIR (comparisons, arithmetic, `c = c + 1`, and `f(two()) == 4` through a lambda); `range_refinement_self_test` passes on the JVM with the TIR lowering on (21 of 21).
