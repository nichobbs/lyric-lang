# D1437: strict mode no longer tolerates an extern-interface `impl` member the typed IR cannot lower (docs/70 phase 4b part 23)

**Status:** accepted; implemented. Step 1 of D1125.

## Context

D1308 let strict mode (D1124) tolerate three families of function staying on the AST lowering, each a prefix or marker of the census reason: `no TIR body`, the `impl` members of an extern interface the typed IR did not lower yet (#10051), and a receiver of a restored package's type with no layout (#9933). The extern-interface family had three shapes: a primitive array parameter (`byte[]` D1433, the other element types D1435), an array result (D1422, D1435), and a host method of a class from a Maven jar built as a builtin (D1434). D1436 refuses the two shapes that crashed on both lowerings (J014, J015).

## Decision

`strictTolerated` drops the extern-interface family: `externImplReasonPrefix` and the relabelling in `tirTryExternImplMethod` are deleted, which is now `tirTryMethod` for an `impl` member. An extern-interface `impl` member the typed IR cannot lower is an ordinary fallback and a `J0010` under strict mode, like any other function. The census of the three `compiler-self-tests-jvm` jobs on #10082's head (the first with all three fixes) lists no row of the family.

`no TIR body` and `which has no layout` stay until their census rows are read: see D1125's step 3 for what removing them takes.
