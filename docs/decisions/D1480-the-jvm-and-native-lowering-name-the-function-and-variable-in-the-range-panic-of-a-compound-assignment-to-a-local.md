# D1480 — The JVM and native lowering name the function and variable in the range panic of a compound assignment to a local (#9888)

**Status:** shipped

A compound assignment to a local `var` or an `inout` parameter of an inline range type (`x += n` with `x: Int range 0 ..= 3`) panics when the result leaves the range. The AST path and the MSIL lowering (D1411) name `<function> <variable>` (`Rg.bump x must be in Int range 0 ..= 3`); the JVM and native typed-IR lowerings named the subject `value`, because the checker records no range subject for a local and `LocalId` carries no name.

**Decision.** The name is read where the lowering can see it, as MSIL does:

- `Lyric.Tir.Walk.declaredLocalNames` returns the name of every `var` a body declares, by local id. MSIL's private copy (`varNamesOf`) is removed in favour of it.
- JVM: the lowering context holds `localNames` (the body's `var`s and the function's parameters, shared with nested lambdas) and, while a compound assignment to a local is lowered, `assignSubject`, which `checkRangeOfStore` names ahead of the checker's recorded subject. A nested assignment in the operand saves and restores it.
- Native: the lowering context holds the function's range owner (`Pkg.f`, from its DefPath key) and `assignSlot` names a local or parameter from the slot's own name; a field, element or global keeps the checker's subject.

**Tests.** `range-refinement-e2e.sh` gains `localcompound`, `fnlocalcompound` and `inoutcompound` (the exact message on dotnet, the JVM and native, 21 cases); `jvm-via-tir-e2e.sh` compares the `rangeopspanic.l` message exactly, where it compared it up to the subject.

**Found on the way.** A JVM program with an `inout` function that nothing calls does not start (`NoClassDefFoundError: Lyric/Lyric$Ref$I`), range type or not (#10138); the harness gives that case its own declarations.
