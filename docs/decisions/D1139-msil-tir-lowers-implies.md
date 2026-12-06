# D1139: `implies` is lowered from TIR on dotnet (docs/70 phase 4c, part 7, slice 7)

**Status:** accepted; implemented. Extends D977.

## Context

The contract elaboration turns `a implies b` in a postcondition into a short-circuit node (`ShImplies`) in the asserts it writes into the body; the TIR lowering covered `and` and `or` only, so a function whose postcondition used `implies` stayed on the AST path (the census over the compiler and standard library closure counted it among the short-circuit fallbacks).

## Decision

`a implies b` is `not a or b` with `b` evaluated only when `a` holds: branch to the true result when `a` is false, then to it when `b` is true, else `false`. The coalescing operator (`ShCoalesce`, on a nullable or an `Option`) stays a counted fallback with its own reason.

## Verification

`scripts/ci/msil-via-tir/implies.l` (a postcondition `(n % 2 == 0) implies (result > 0)` over a true premise with a true and a false conclusion, a false premise, and the violation panic) lowers both functions from TIR with output and panic identical to the AST build.
