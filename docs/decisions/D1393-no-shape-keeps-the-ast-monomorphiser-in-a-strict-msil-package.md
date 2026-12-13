# D1393: no shape keeps the AST monomorphiser in a strict MSIL package (docs/70 phase 4c part 21)

**Status:** accepted; implemented. Extends D1383 (a strict package skips the AST monomorphiser by default) and removes its `astOnlyShapesMsil` predicate; follows D1391 (async generic instances) and D1392 (protected members from TIR).

## Decision

D1383 kept the AST monomorphiser for a file that declares a `protected` type or an `async` generic function, the two shapes the typed IR did not yet lower on MSIL. D1391 gave an async generic instance a state machine of its own and D1392 lowers the members of a protected type from TIR, so neither needs the AST copies any more: `astOnlyShapesMsil` is deleted and `skipAstMonoMsil` is `pipeSkipsAstMono` alone (a strict package skips the AST monomorphiser). `lyric-ui` (protected types, lambdas calling generics) builds in strict mode, as every library does that builds without it (`msil-skip-ast-mono-e2e.sh`).

## A lambda lifted out of an `impl`, record or protected member is dead with its item

Deleting the predicate exposed a gap in the dead-body machinery of D1383 that also exists on main for a strict file with no protected type: the AST lowering of a member the typed IR took fails on its call of a generic (no AST copy, the diagnostic is dropped), so the lambda argument is never lowered, its captures are never registered, and the lambda lifted out of it fails with T0115 (`impl Pager for Store { async func page(first: in Int, ascending: in Bool) { sort(xs, { a, b -> cmp(ascending, a, b) }) } }`, `examples/ui-customers` `Store.page`). `lambdaOwnerOfItemMsil` tagged only the lambdas of top-level functions. It now tags the lambdas of an `impl`, a record and a protected type with an item-level owner key (the item's position, as one item has many members and a lambda is lifted out of the item as a whole), and `markItemOwnerTakenMsil` records the key as taken when the typed IR lowered every member of the item that has a body (the census count rose by exactly that number), so the existing `ownerDead` rule stubs the lifted bodies. An item with a member that is not lowered from TIR keeps its lambdas live, so a real problem there is still reported. The change stays within the `lambdaOwnerOfItemMsil` and `tirTakenOwners` sites (agreed with 4c part 19, who owns the area).

## The #1939 diagnostic stays

The un-annotated lambda parameter refusal of #1939 (`mq.l`'s `consume(timeoutMs, { m -> record(slot, m) })`) lowers from the typed IR: the checker typed `m`, and `lyric-conformance` builds in strict mode with every function lowered from TIR. The refusal is reported as a diagnostic by the AST lowering of the function's dead body (D1383), which still runs first and is dropped when the typed IR took the function. It goes with that AST lowering (#8613), not before: nothing short of not lowering a TIR-taken body from the AST removes the case.

## Verification

`scripts/ci/msil-via-tir/impl_lambda_strict` (the repro above, built strict and not strict with the same output), `msil-skip-ast-mono-e2e.sh` (every `lyric-*` manifest builds in strict mode that builds without it, the project and restored e2e scripts in strict mode), `msil-via-tir-e2e.sh`, the census and the library tests.
