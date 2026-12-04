# D977: Contract clauses reach the MSIL TIR lowering as asserts through `Tir.Contracts` (docs/70 phase 4c, part 4, slice 3)

**Status:** accepted; implemented.

## Context

The MSIL TIR lowering sent every function with a `requires:`, `ensures:` or `invariant:` clause back to the AST path ("a function with contracts"), because the clauses were not lowered. The JVM (D939, D990) and native (D502) run `Lyric.Tir.Contracts` over the TIR, which turns the clauses into asserts in the body and the postconditions into a check at every way out, and lower the result.

## Decision

1. **The bridge elaborates the bundle's contracts.** `Msil.Bridge.msilBundleTir` runs `pipeContractsTir` over the bundle after `?` and before `Tir.Mono`, so an instance of a generic function carries its generic's clauses. `enabled` is the build's own policy, the `contractsEnabled` argument the AST path's middle end takes (a profile that turns contracts off turns the clauses off on both paths). The standard library is not in the bundle (it is a prebuilt assembly), so its always-on contracts stay where they are.
2. **The lowering accepts clauses once elaborated.** `TirUnitInput.contractsElaborated` is `true` for every unit, and `lowerTirFunctionAs` rejects a function with clauses only when it is not (`hasClauses and not contractsElaborated`, as the JVM); a protected entry's barrier stays a fallback. `assert` was already lowered as `if not cond { panic(msg) }`, so the message is the AST elaborator's: `PreconditionViolated: <Package>.<function> requires <clause text>`.

## Verification

`scripts/ci/msil-via-tir/contracts.l` (3 of 3 lowered) runs both ways in `msil-via-tir-e2e.sh`; its last call violates a precondition and both builds exit 134 with the same first line of the unhandled exception.
