# D1644: The JVM's headers convert no type expressions (#8894)

**Status:** accepted; implemented.

## Context

After D1625 the JVM still converted AST `TypeExpr`s for interface method descriptors, C bindings and their callback trampolines, async generators, `@externTarget` bodies, the result of `main`, distinct types and `config` fields.

## Decision

- All of those read `jvm/codegen/08_sigs.l`, so a header and the calls linked against it come from the same typed declaration. A missing signature is `J031`.
- A callback trampoline's parameters are the callback type of its `extern func` parameter with the `NativeUserdata` rewrite applied (`jvmCallbackSigTypes`), which is what the trampoline is written over.
- `typeExprToJvm` and its variants are deleted, with the `FuncCtx.externTypes` field that only they read.

## Not covered

The extern-type maps (`externSeed*`, `ownAwareExternTypes`), `spellImportedAliases` and the `BareFuncRef` maps stay. The headers still resolve the interface an `impl` names through them. They go once the headers resolve it from the `TImplDecl` rows (#10544 supplies the rows for impls with no members), which is also what `Lyric.AliasRewriter` and `Lyric.TypeAliasResolve` wait for.
