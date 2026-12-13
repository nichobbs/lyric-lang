# D1399: a native protected entry checks `requires:` before it waits on its `when:` barrier (#10009)

**Status:** accepted; implemented.

## Problem

docs/08 §8.2 orders an entry call: admission invariant, then `Pre_e` (`requires:`), then `Barrier_e` (`when:`), then the body. MSIL and JVM follow it (`Lyric.ContractElaborator.applyBarrierProtocol`, then the `requires:` asserts prepended). The native TIR lowering emitted the barrier wait in `Lyric.LlvmTir.assembleFn` before lowering a body that `Tir.Contracts` had already given its `requires:` asserts, so an entry whose precondition was false waited on a barrier that nothing could open and the program hung instead of failing with `PreconditionViolated`.

## Decision

The native lowering places the wait after the body's leading `requires:` assertions and keeps `Tir.Contracts`' output unchanged for every backend.

1. `lowerBodyAfterRequires` finds the last top-level statement of the body block that is a `PreconditionViolated` assertion, lowers the statements up to it, emits the wait, then lowers the rest. A body with no such assertion (contracts off, or no `requires:`) waits first, as before.
2. The `old(..)` snapshots that `Tir.Contracts` binds ahead of the assertions (so they hold the call's starting state even when a precondition fails) are lowered after the wait. Per §8.2 `F.old` is taken once the barrier has admitted the call; lowering them before the wait would give a postcondition a stale `old(x)` when the entry waited and another entry changed `x`.
3. The boundary entry checks that precede the `requires:` asserts stay before the wait.

The admission invariant is not a native entry check today (`Tir.Contracts` emits the protected type's invariants as exit assertions only), so there is nothing to order before `requires:`; the invariant-on-entry question is separate from this entry.

## Verification

`llvm_project_self_test.l` (run by `scripts/ci/native-backend-self-tests.sh` under AddressSanitizer): the issue's repro fails with `PreconditionViolated` and does not time out; an entry whose `requires:` holds still waits and is woken when another entry opens the barrier, with an `ensures:` over `old(..)` that holds only because the snapshot is taken after the wait. The harness bounds a run at 60 s and reports `timedOut`, so a regression fails the assertion rather than hanging the suite.
