# D1715: the MSIL bridge checks that predicted function tokens name their functions (I0051) (#8894, #10671)

**Status:** accepted; implemented.

## Context

`Msil.Codegen.addPackageTokens` predicts MethodDef and Field rows by walking a package's items, and emission walks them
again. Nothing compared the two. A disagreement of one row compiles cleanly into calls of the wrong method: `val u: Unit =
(())` emitted a `.cctor` the prediction had not counted, and the program never ran `main`.

## Decision

After lowering, each predicted MethodDef token of a function must name a method called by a dot-separated suffix of the
function's qualified name, or by that suffix with `_` for `.` (a wire's methods). Otherwise the build fails with I0051.
The check is of names, not signatures, and covers functions; a drift earlier in the tables moves the functions of the
host classes, which come after the type rows, so it is caught through them.

## Consequences

A future disagreement between prediction and emission is a build failure. The check is a guard while #8894 moves both walks
onto one member list.
