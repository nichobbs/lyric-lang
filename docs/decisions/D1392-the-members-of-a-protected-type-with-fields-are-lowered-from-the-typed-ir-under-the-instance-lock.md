# D1392: the members of a protected type with fields are lowered from the typed IR under the instance lock (docs/70 phase 4c part 21)

**Status:** accepted; implemented. Extends D1209 (protected types with no fields) and D1207 (strict mode); agreed with the coordinator on the order of `requires:` and the barrier wait (docs/08 §8.2).

## Problem

The typed IR carries no locks: a protected member's `when:` barrier is `TFnDecl.barrier` and "backends lower locking and the wait from this" (docs/70 §6.2). The MSIL TIR lowering refused every member with a barrier and had no seam for the members of a protected type at all, so each `entry` and `func` of a protected type with fields stayed on the AST path. That path needs the AST monomorphiser's copy of every generic it calls (`lyric-ui`'s `mapKeys` in an `entry`), so a package with a protected type could not skip it.

## Decision

`lowerProtectedMsil` keeps emitting the class, fields and method headers (the runtime representation and the ABI do not change) and swaps the body of each member for the TIR lowering when it covers it (`tirTryProtectedMemberMsil`, `TirLower.lowerTirFunctionLocked` with a `ProtLock`). The body is what the AST path emits: `Monitor.Enter(this)`; a `try` whose `finally` is `Monitor.PulseAll(this)` (when any member of the type has a `when:` barrier, normal or exceptional exit) and `Monitor.Exit(this)`; a `return` inside it stashes its value and leaves to the epilogue.

The member's own barrier is `while not (barrier) { Monitor.Wait(this) }` after the entry checks, not before: docs/08 §8.2 orders the admission invariant, the `requires:` clauses and then the barrier, so a precondition that fails fails at once. `Tir.Contracts` counts the leading statements of the elaborated body that are those checks (`TFnDecl.entryChecks`: the `old` snapshots, the boundary checks, the `requires:` asserts) and the lowering waits after them. The native lowering waits before the `requires:` checks (`assembleFn`), which contradicts §8.2; that is #10009 and is not changed here.

docs/01 §7.5 states the order.

## Verification

`scripts/ci/msil-via-tir/protected_members.l` (11 of 11 functions from TIR, identical output on both lowerings): an `entry` and a `func` with `return` in a branch, an entry that panics, an invariant, a `when:` barrier with a `requires:`, and a generic protected type; its last call's `requires:` fails with `PreconditionViolated` where waiting first would block for ever. `slice_of_slices` lowers its protected `func` (7 of 7). `lyric-ui` builds with the AST monomorphiser skipped.
