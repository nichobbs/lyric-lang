# D1386: a float literal argument to a `Float range` parameter; two instance heads that reach one JVM method name (docs/70 phase 4b part 20)

**Status:** accepted; implemented.

## Problem

1. `probability(0.75)` with `func probability(x: in Float range 0.0 ..= 1.0)` gave I0002 "the builder has no case for an argument conversion from Double to Float range 0.0 ..= 1.0". `convertValue` retypes a `Double` literal to `Float` where a `Float` is expected, and a `Float` takes `CvRangeCheck` into its range, but nothing joined the two: `convKindOf` needs the argument's type to equal the range's underlying type, and a literal is `Double` until it is retyped. `floatrangepanic.l` (D1360) bound a `Float` first to avoid it.
2. `erasedInstanceName` writes every character of an instance head outside `[A-Za-z0-9]` as `_`, so `f[param(A::Box,0)]` and `f[param(A__Box,0)]` reach one name (4b part 19's review note on #9962). Both would be emitted as methods of one name and descriptor.

## Decision

1. `convertValue` retypes a `Double` literal, or the negation of one, to `Float` and gives the result the `CvRangeCheck` of the `Float range` that was expected. Only a literal takes this path (`isDoubleLiteral`); any other `Double` is still not a `Float range`.
2. `tirOnlyFunctions` claims each instance's method name (`claimInstanceName`, name to head). A second head with the same name is not emitted and is a census fallback naming the clash, which fails the build under strict mode, instead of a duplicate method.

## Verification

`floatrangepanic.l` passes the literal `0.75` directly (output and census unchanged); `tir_lower_names_jvm_self_test` pins `claimInstanceName` (same head twice, a different head with the same name).
