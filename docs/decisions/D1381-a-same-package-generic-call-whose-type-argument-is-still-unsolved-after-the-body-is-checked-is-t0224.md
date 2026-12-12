# A same-package generic call whose type argument is still unsolved after the body is checked is T0224 (docs/70 phase 5b part 4, D1381)

## Context

The checker records a call whose type argument neither its arguments, its expected type nor a written type argument fix in `SymbolTable.unsolvedCallSites`, and `reportUnsolvedTypeArgs` turns each such site into T0224 once the body is checked (D339, D381, D383). A generic of the package itself was skipped ("the monomorphiser reports what it cannot"), and D1380 recorded only those whose parameter the result does not mention (`noneOf`). The rest (`val b = newBag()` never used again, a bare `emptyBox()`) reached the TIR builder untyped and ended in `I0002 ... the checker gave no usable type`, an internal compiler error on user code. The AST monomorphiser's `M0002` is not the answer: M0002 is to be subsumed by T0224 and the monomorphiser retired, and a function kept on the AST path blocks the AST deletions.

## Decision

A call of a generic of the package itself is recorded like an imported one, whether or not the result mentions the parameter. What fixes it is what already fixes an imported call: the call's expected type, another argument, a written type argument, and, new here, the arguments of a method call on its result: `emptyBox().orDefault(5)` closes the receiver's type (`pickAtClosedReceiver`), and `recordReceiverCallSolution` records that solution against the call that made the receiver, as if the closed receiver had been its expected type. A site nothing fixed is T0224 at the call that introduced it, on every target, before any backend runs.

## Consequences

`val b = newBag()` with no later fix and a bare `emptyBox()` are T0224 (reject corpus cases `unpinned_same_package_unused_binding` and `unpinned_same_package_bare_call`, dotnet and JVM); `emptyBox().orDefault(5)`, an annotated binding and a declared result stay accepted and run. A binding that is only used (`val b = newBag(); size(b)`) never fixed a same-package generic and is T0224 now where it was M0002. The same receiver-chain form on an imported generic is also fixed by this. Pinned by the cases in `typechecker_self_test.l`.

The language reference states the rule in section 2.11's T0224 paragraph (docs/01, the "type annotations needed" rule, with `val b: Bag[Int] = newBag()` as the fix) and the book's diagnostics appendix lists it.
