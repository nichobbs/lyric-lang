# 2026-12-14: `Tir.Contracts` applies the release contract policy (D1191, #9763)

docs/70 phase 4b, part 10, slice 1.

- `TFnDecl.requiresPublic`, `elaborateBundleWith(..., releaseElided)` and `pipeContractsTir(..., releaseElided)`: a release-elided package's `ensures:` and the `requires:` of its non-public members are not lowered into asserts; public `requires:` and protected invariants stay.
- Native's `release-contracts-e2e.sh native` now passes (it failed on main: native checked every clause in a release build) and runs in the `native-backend-self-tests` job. The JVM no longer keeps release-elided functions with clauses on the AST path.
