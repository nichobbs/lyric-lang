# D1418 - MSIL lowers a `val` of a single-case constructor pattern from the typed IR (docs/70 phase 4c part 23)

**Status:** shipped (#10047: the "a destructuring let" refusals)

`val Only(n, hue) = t` where `Only` is the one case of its union (T0146 rejects a pattern that can fail: a `val` has no failure path) fell back to the AST lowering because `irrefutable` accepts only wildcard, binding, tuple and record patterns, and a constructor pattern's case test branches to a failure label. `lowerStmt` now lowers such a `let` through the same `lowerPatTest`, with the failure label placed on a branch that panics ("a destructuring let did not match its pattern") and is never taken; a pattern `irrefutable` already accepts keeps its path with no label placed.

`scripts/ci/msil-via-tir/let_ctor.l` (registered in `msil-via-tir-e2e.sh`, 3 of 3 functions lowered from TIR) covers it; `member_local_shadow_self_test.l`'s `destructureNamedLikeCase` and `freeDestructureNamedLikeCase` were the census's refusals.
