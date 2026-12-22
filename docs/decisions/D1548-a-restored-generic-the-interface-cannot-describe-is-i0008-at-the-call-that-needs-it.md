# D1548: a restored generic the interface cannot describe is `I0008` at the call that needs it (docs/70 phase 5b, #10299)

**Status:** accepted; implemented. Marks a known gap until #10299 lands. Supersedes the hold-back of D1232.

## Context

A consumer specialises a restored generic from the body its package interface carries (D1208, D1232). Since D1543 there is no other source of a body, and a producer emits no free generic function of its own (it is in neither the assembly, the class, nor the linkage table), so a generic the consumer does not specialise cannot be called at all. The lowering then refused the call as `I0004` (MSIL) or `J0010` (JVM), an internal-compiler-error message for an ordinary user program. These cases built and ran with lyric 0.7.16:

1. a parameter or result type whose `invariant:` clauses the interface cannot record (for example one using `match`);
2. a parameter or result of a generic protected type with an invariant (never recorded);
3. a generic whose own `requires:` or `ensures:` uses an expression the interface cannot carry.

A member of a generic type that is not specialised has a working fallback (the producer emits it: reified on .NET, erased on the JVM), so it must not be reported.

## Decision

1. The provider of carried bodies (`pipeCarriedProvider`) records every generic it does not specialise with the reason, including case 3, which it used to treat as having no body.
2. The error is `I0008`, raised only when the lowering actually refuses a call of a held-back generic, in place of `I0004`/`J0010`. It names the calling function, the generic, its package and the reason (`pipeHeldBackRefusal`). Any other refusal keeps its code.
3. `CarriedHeldBack` (a body reaching a private function the declaring package did not emit) is deleted, with `hiddenEmitted`: every build emits its hidden exports (D1205, D1222), so it could not occur.
4. A path dependency on the JVM is compiled from source, so only a jar-restored dependency is affected there.

## Left for later

#10299 makes the three cases carriable; `I0008` marks the gap until then.

## Verification

`scripts/ci/private-helper-carry-e2e.sh` (the three cases on dotnet, no `I0004`), `scripts/ci/heldback-generic-e2e.sh` (a member of the generic type still works), `jvm_stdlib_compiled_bundle_self_test.l` (a jar-restored JVM consumer of case 3), `iface_build_self_test.l`, `tir_mono_self_test.l`.
