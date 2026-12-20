# D1049: a JVM `@externTarget` wrapper is emitted from its declaration, so it is not a TIR fallback

Status: accepted (docs/70 phase 4b, part 6; #8613).

## Decision

A function with `@externTarget("java.Class.method")` has no expression to lower: its wrapper loads the parameters and calls the host member the annotation names (`lowerExternTargetBody`, with the JDK metadata check `F0015-J`), whatever stub body the source writes (`= ()`). The JVM TIR seam used to ask the TIR for a body, so each such function was counted as the fallback `no body` (about 750 in a build of the standard library) and one written with a stub body was lowered from the stub.

- `tirOrAstFunc` hands an `@externTarget` function to the declaration-driven emitter without calling the seam, and records it with `tirNoteExtern`.
- The census has a third list, `TirCensus.externs`. The totals (`N of M functions lowered from TIR`) count neither a lowered function nor a fallback for it; the line ends `(E extern wrappers emitted from their declarations)` when `E` is not 0, so the number stays visible.
- The emitter is not part of the AST lowering that phase 4b deletes: it takes a declaration and the host's metadata, never an expression, so it stays when the AST lowering goes. Native treats `extern func` the same way (a declaration list, never in its census).

## Consequences

The inventory of #8613 loses the `no body` group. A fallback that is left is a function with a body the TIR lowering does not yet cover.
