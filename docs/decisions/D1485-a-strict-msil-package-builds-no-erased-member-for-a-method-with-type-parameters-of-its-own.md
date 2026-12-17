# D1485: a strict MSIL package builds no erased member for an in-body method with type parameters of its own (docs/70 phase 4c part 33)

**Status:** accepted; implemented. Extends D1320 and D1332; supersedes the "stays for interface dispatch and for callers on the AST path" sentence of D1320 for a strict package.

## Context

`Box[T].mapTo[U](self, f: (T) -> U): Box[U]` is one method of the class `Box`1`, and `Box[U]` is another class, so a method with its own type parameters (MVAR) is not buildable (docs/43 Q-GEN-002) and the typed IR cannot lower the erased member the AST lowering builds. D1320 made `Tir.Mono` instantiate every closed call of such a member into a static `__TirInstances` function and kept the erased member "for interface dispatch and for callers on the AST path". `strictTolerated` named its fallback ("an erased member with type parameters of its own") for that reason, which is the last genuine entry the flip of strict mode to every package (D1404) cannot keep: strict mode exists to refuse an AST body.

## Decision

In a strict package, an in-body method of a generic record with type parameters of its own gets no MethodDef at all:

- **No AST caller, no interface slot.** Every closed call is rewritten to its instance (D1320), so nothing calls the erased member. An in-body method implements no interface method (an `impl` member does, and keeps lowering from the typed IR, D1426), and a record that is not generic keeps its members (D1426 lowers them). A method of a generic interface with own type parameters is not affected.
- **After the contract.** `Lyric.Pipeline.pipeDropErasedOwnMembers` removes the members from the lifted file, and the MSIL bridge does so only for a package that skips the AST monomorphiser (`skipAstMonoMsil`), after `embedLyricContract` has taken the file with them. The contract keeps the member and its body: a consumer's `Tir.Mono` makes its instance from that body, and the checker of a restored consumer resolves the call through it. Dropping before the contract made a consumer fail with `T0113: no method 'mapTo'`; that reference was the bug, and the order here fixes it. The package's own `addPackageTokens` pre-scan, row budget and lambda hoisting see the file without the member, so its MethodDef row is not reserved and no lambda of its body is lifted.
- **The JVM is untouched.** It dispatches through the erased member (D1283, D1302).
- **A package that is not strict** (the AST path, and a single-file build, which does not skip the AST monomorphiser yet) keeps the erased member and its tolerated fallback until the flip.

## Verification

`scripts/ci/msil-via-tir-erased-member-e2e.sh` (in the compiler self-test batch): a library `ErasedLib` with `Box[T].mapTo[U]` and `pairWith[U]` is built strict (0 of 0 functions, no fallback, no I0004); an application package calls both at `Int` and `String` through the library's restored generic layout (docs/70 interface path), is built strict (6 of 6 from the typed IR, no fallback), and prints what the AST build of both prints and what the program is specified to print.
