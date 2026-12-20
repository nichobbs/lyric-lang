# D917 - T0232 pairs a named argument with its parameter

**Status:** accepted, implemented in `Lyric.TypeChecker` (docs/70 phase 3c; #9531, found by phase 4a part 13's native `inout` suite migration)

## Decision

`reportInoutSelfThroughInterface` (D751) compared the call's arguments to the method's parameters in source order, so `k.mk(other = o, j = 3)` matched `other = o` against `j: Int` and reported T0232 for an interface-typed argument that is accepted when written positionally. It now pairs the arguments with the parameters the way the call's other checks do (`argIndicesInParamOrder`, named arguments by name), so the rule applies to the argument bound to the `out`/`inout` `Self` parameter however the call is spelled, in both directions: a named concrete-typed argument is still T0232.

## Tests

`typechecker_self_test.l`: named, reordered and positional forms of an interface-typed argument are accepted; the same three with a concrete-typed argument are T0232.
