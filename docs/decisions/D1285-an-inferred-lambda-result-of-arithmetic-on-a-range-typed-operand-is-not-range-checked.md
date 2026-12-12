# D1285: an inferred lambda result of arithmetic on a range-typed operand is not range-checked (docs/70 phase 3c part 14)

**Status:** accepted; implemented. Extends D1281 (range arithmetic typed as the underlying type) and D1254.

## Context

The checker gives the inferred result of `{ k: Int range 0 ..= 3 -> k * 2 }` the range type of `k`. Since D1281 the body `k * 2` is an `Int`, so the builder's conversion of the lambda body to its result type inserted a `CvRangeCheck` against `0 ..= 3`, and `f(two()) == 4` panicked `RangeViolated` inside the lambda once a backend lowered it from TIR (reported by the JVM session). The AST path checks bindings, arguments, assignments and the returns of declared functions; it never checks what a lambda yields.

## Decision

`buildLambda` leaves the body at its own type when the lambda's result type is a range type whose underlying type is the body's: the body (and the tail of a block body) is retyped as the result type with no conversion (`retypeResult`), which is the typing the arithmetic had before D1281 and which every backend reads as the underlying representation. A lambda body of any other type still goes through `coerceBranch`.

## Verification

`tir_build_self_test.l` ("the inferred result of a lambda over a range-typed parameter is not range-checked"): the lambda builds, the package verifies and the lambda body holds no `CvRangeCheck`. `scripts/ci/jvm-via-tir/lamrange.l` prints `true` on the AST path and from TIR.
