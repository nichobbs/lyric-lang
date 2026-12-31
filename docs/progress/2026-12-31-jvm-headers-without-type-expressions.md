# JVM headers convert no type expressions (#8894)

The JVM backend's remaining header sites (interface descriptors, C bindings and callback trampolines, async generators, `@externTarget` bodies, `main`, distinct types, `config` fields) read the typed IR's declarations, and `typeExprToJvm*` is deleted (D1644). The class files of the standard library, `examples/ui-customers`, `lyric-mq`, `lyric-resilience` and `lyric-conformance` are unchanged.

Remaining for #8894 on the JVM: resolving an `impl`'s interface from the `TImplDecl` rows (#10544 added the member-less ones), then deleting the extern-type maps, `spellImportedAliases` and the `BareFuncRef` maps.
