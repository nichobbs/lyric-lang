# JVM `impl` interfaces come from the typed IR (#8894)

The JVM backend no longer resolves the interface an `impl` names from the written name: class headers and the call registry read the `TImplDecl` row (D1645, `J032` when a compiled package has none). The class files of the standard library, `examples/ui-customers`, `lyric-mq`, `lyric-resilience` and `lyric-conformance` are unchanged.

Remaining for #8894 on the JVM: deleting the extern-type maps, `spellImportedAliases` and the `BareFuncRef` use, which the call registry and wire initialisers still read.
