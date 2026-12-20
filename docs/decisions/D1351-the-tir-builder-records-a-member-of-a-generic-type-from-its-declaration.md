# D1351: the TIR builder records a member of a generic type of another package from its declaration (docs/70 phase 5b part 4, #9952)

**Status:** accepted; implemented. Extends D579 (a method of a generic type counts the owner's parameters first) and the generic-interface case of #7791.

## Problem

A method of a generic record declared in another package, called at two instantiations in one function (`b.get()` on a `Box[Int]`, `s.get()` on a `Box[String]`), was a hard `I0003` on every target: `call-arg-type: expected Box[Int] but found Box[String]`. `buildMethodCall` records the callee with `noteFuncSymN(env, sym, site.sig, Some(recvTyDecl), ...)`, first-wins per symbol. `site.sig` is the checker's pick already instantiated at the receiver's arguments and `recvTyDecl` the call's closed receiver type. A member of the call's own package has its entry from the declaration (`ownFnEntry`), so the call never writes one; a member of another package (a sibling package of the build or a restored one) got the first call's instantiation as its declared signature, and the verifier checked every later call at other arguments against it.

## Decision

`noteGenericOwnerMethodSym` records such a member from its declaration: `symTableMethodSigs` finds the declared signature (matched by span, as `noteGenericIfaceMethodSym` does for an interface), the receiver is the owner over its own parameters (`Box[T]`), and `noteFuncSymN` lays out the owner's parameters first with the member's. A member the lookup does not find is recorded from the call as before. `buildMethodCall` calls it for a call whose type arguments outnumber the member's own generics and that is not a dispatch on an interface.

## Verification

The two-instantiation program builds and runs on dotnet (restored library and two packages of one build) and on the JVM: `scripts/ci/msil-via-tir-restored-e2e.sh` (`Box[Int]` and `Box[String]` in the application) and `scripts/ci/jvm-via-tir/twoinst/` in `jvm-via-tir-e2e.sh`, both with every function lowered from TIR.
