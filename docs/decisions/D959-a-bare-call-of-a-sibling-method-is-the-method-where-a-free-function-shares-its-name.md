# D959 - A bare call of a sibling method is the method where a free function shares its name

**Status:** accepted, implemented in `Lyric.TypeChecker` (docs/70 phase 3c; #9577, found by the JVM TIR sweep of phase 4b, D945)

## Decision

In a record, impl or protected-type body, a bare call `probe()` where the enclosing type declares a method `probe` and the package a free function `probe` calls the method: the method wins (pinned on both targets since #6489 by `self_method_call_jvm_self_test.l`). The AST backends order their `selfClass` arm before the general function lookup, so they were right; the checker was not. `findDirectSigPick` resolves a bare name through the by-name signature table, picked the free function, and `recordCalleeSite` recorded it as the call's callee (`calleeByNode`, `callSigByNode`) before the member path ran. The TIR builder reads those tables, so a backend lowering the body from TIR called the free function (the JVM via-TIR build returned 1 where 2 is the answer).

`siblingMethodOverFreeFunction` (`typechecker_exprs.l`) runs on the pick of a call the checker has already classified as a bare sibling-method call (`isMemberCallee`): when the enclosing type has a method of that name and the pick resolves to a registered free function, it returns no pick, so the free function is not recorded and the call is the method call the member path records. Every other pick is left as it was, including a call with no shadowing free function, which never had a by-name pick.

## Tests

`tir_build_self_test.l`: a bare call shadowed by a sibling method is a call of the method (the callee takes `self`); the existing sibling-call cases are unchanged. `self_method_call_self_test.l` and the JVM `self_method_call_jvm_self_test.l` keep pinning the run-time behaviour.

## Consequences

The JVM TIR lowering no longer falls back for this shape (D945, D946 kept it on the AST path until the builder recorded the method): its guard, and the per-function sibling-method names it read (`siblings`, `siblingMethods`, `methodNames`), are removed, and `scripts/ci/jvm-via-tir/shadows.l` now requires every function, including the bare call, to lower from TIR.
