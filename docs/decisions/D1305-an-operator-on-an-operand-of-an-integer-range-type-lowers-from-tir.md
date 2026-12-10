# D1305: a comparison on an operand of an integer range type lowers from TIR (docs/70 phase 4b part 15)

**Status:** accepted; implemented. Extends D1267 and D1281 (the builder checks arithmetic on a range-typed operand where it is assigned).

## Problem

The census of main's latest green push run (`range_refinement_self_test.l`: 8 functions, `Grpc.serverConfigProblem`) still names `an operator on Int range 0 ..= 3` and `an operator on Int range 1 ..= 65535`. D1281 made the builder type arithmetic on a range-typed operand as the underlying type, so `a + b` lowers; a comparison (`c == 0`, `c > 1`) still reached `primOf` with the operand's own `TRefined` type, which refused it.

## Decision

`primOf` takes an operand of an `Int`, `Long`, `UInt` or `ULong` range type as the underlying integer: an operator does not check the range (the range is checked where a value is assigned to a range-typed place, and D1281 makes the builder type arithmetic as the underlying type, so the assignment sees an unchecked value and checks it). A `Double` range stays refused: the type carries no float bounds (3c part 14's builder gap).

## Verification

`scripts/ci/jvm-via-tir/rangecmp.l`: 5 of 5 functions from TIR (3 of 5 before); `range_refinement_self_test` keeps passing on the JVM.
