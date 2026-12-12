# An unpinned call of a same-package generic the checker left untyped is the user's error, not a builder gap (docs/70 phase 5b part 4, D1381)

## Context

D1380 makes the checker report T0224 for a call of a same-package generic whose type parameter its result does not mention. A parameter the result does mention (`func newBag[T](): Bag[T]`, `func emptyBox[T](): Box[T]`) is left to the receiver, open-binding and T0154 machinery, which fixes it from a later use (`emptyBox().orDefault(5)` runs). When nothing ever fixes it (`val b = newBag()` never used again, a bare `emptyBox()`), the checker records no type for the call and the TIR builder reported `I0002 ... the checker gave no usable type for an expression the checker could not type`: an internal compiler error on user code (the coordinator's condition on #9990).

## Decision

In `buildExprBody`, a call of a generic function of the package (no local shadowing the name, not an imported one) with no type recorded by the checker is recorded as a rejection of the program (`rejectUnpinnedGenericCall`), not a builder gap. A rejection is not reported by the gate (D616, `pipeTirDiagnostics`): the function stays on the AST path, whose monomorphiser refuses the call as `M0002` with its own advice (annotate the binding or write the type argument). The user sees one proper diagnostic, on every target.

## Consequences

Pinned by the reject corpus cases `unpinned_same_package_unused_binding` and `unpinned_same_package_bare_call` (`M0002`, dotnet and JVM); the accepted receiver-chain form is `typechecker_self_test.l`'s hoisted-receiver test and runs end to end.
