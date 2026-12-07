# D1230: an interface method whose signature names `Self` gets its symbol entry at a bound call (docs/70 phase 3c part 12)

**Status:** accepted; implemented. Fixes a user-visible I0003 on a generic call of an interface method that takes or returns `Self`.

## Decision

`tsigOf` converted a method signature in a context with no `selfIface`, so `Self` failed to convert, `noteFuncSymN` dropped the error, and the call `x.pk(y, c)` of `viaBound[T](..) where T: Pick` had an `Interface` callee whose method symbol had no entry: the verifier reported "interface method #N is not defined by any loaded package". The call site now passes the interface to `noteFuncSymN`/`tsigOf`, which convert `Self` as `tySelfOf(iface)` (the verifier substitutes the receiver's type for it); `noteGenericIfaceMethodSym` does the same for a generic interface.

## Verification

`tir_build_self_test.l`: the bound call builds and verifies. `scripts/ci/tir-builder-shapes-e2e.sh` `self_typed_bound_call` builds and runs it (exit code 0 on dotnet).
