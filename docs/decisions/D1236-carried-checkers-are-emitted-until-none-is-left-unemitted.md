# D1236: carried checkers are emitted until none is left unemitted (docs/70 phase 3c part 12)

**Status:** accepted; follow-up to D1238, from the review of #9862.

## Decision

`Tir.Mono.monoBundleCarried` emitted the construction checkers a carried body asked for (D1238, `MCtx.carriedFns`) in one pass, after the first `drainWork`. A later drain, or `instantiateIfaceMethods` under `functionsOnly`, can reach another carried generic (one generic's instance calls another carried generic whose result is an invariant type) and so add checkers after that pass: they were recorded and never emitted, leaving the instance's call to `__lyric_checked_T` with no callee.

The pass now loops with a cursor (`emitCarriedFns`): emit the checkers not yet emitted, drain the work, run the interface-method instantiation (`functionsOnly`), and repeat until neither the work list nor the carried list grows; the impl instantiation of the full mode runs once afterwards and is followed by a final drain of anything it added. A checker is still emitted once (`carriedFnSeen`) and placed in the package of the first generic that needed it.

## Verification

`tir_mono_self_test.l`: `outer[T]` (carried) calls `make[T]` (carried, returns an `Acct` with an invariant) which is only reached while `outer`'s instance is drained: the instance `make[Int]` calls `__lyric_checked_Acct`, the checker is a function of the output and the bundle verifies.
