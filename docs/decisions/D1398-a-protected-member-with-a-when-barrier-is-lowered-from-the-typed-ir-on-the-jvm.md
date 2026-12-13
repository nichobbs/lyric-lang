# D1398: a protected member with a `when:` barrier is lowered from the typed IR on the JVM (docs/70 phase 4b part 21)

**Status:** accepted; implemented. Completes D1397's first decision: with the members of a protected type asked from the typed IR first, a member with a `when:` barrier (`Gate.take`, `Slot.put`) was refused ("a function with contracts") and, in strict mode, failed the build (J0010).

## Decision

`TirLower.tirTryProtectedMember` lowers a member of a protected type with the typed IR's `barrier` (`TFnDecl.barrier`), as `lowerTirFunctionLocked` does on MSIL (D1392):

1. The method is `synchronized` (the caller, `tirFirstProtectedMember`), so the instance monitor is held for the whole body.
2. After the entry checks (`TFnDecl.entryChecks`, the leading statements `Tir.Contracts` wrote: `old(..)` snapshots, boundary checks, `requires:` asserts) the member waits on its own barrier: `while not (barrier) { this.wait() }`, which releases the monitor until another member's exit wakes it (docs/08 section 8.2: `requires:` first, then the barrier).
3. When any member of the type has a barrier, the body runs in a region (`Fin.notifyThis`) whose finalizer is `this.notifyAll()`, on the fall-off, before a `return`, and on an exception, as the AST lowering's `defer { __lyric_protected_notify() }` does.

A record method, an `impl` member or a free function with a barrier is still refused.

## Verification

`scripts/ci/jvm-via-tir/protectedbarrier.l`: a `put` and `take` over a `when: not full` / `when: full` slot, and a consumer spawned before the producer fills the slot blocks until `put` wakes it; every function lowers from TIR with and without the AST monomorphiser. The thirteen files of the JVM generics batch that failed with `LYRIC_JVM_SKIP_AST_MONO=1` after D1397 (the by-reference instances #10036 fixed and these two barrier files) pass.
