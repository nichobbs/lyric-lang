# D1062 - An unqualified `impl` of an imported Lyric interface is not a JDK interface impl

**Status:** shipped (#9069 item 2)

## Decision

On the JVM, `implIfaceExternDottedFqn` (`lyric-compiler/jvm/codegen/06_items.l`) decides whether `impl I for T` names an extern (JDK) interface by looking `I` up in `externTypes`. That map is also seeded with the bare names of the imported packages' non-generic Lyric types, so `impl FlagStore for X`, with `FlagStore` another package's Lyric interface, was classified as a JDK interface impl: the slice-narrowing signature path gave `listFlags(): slice[FlagEntry]` the descriptor `()[LFlags/FlagEntry;` instead of the erased `()[Ljava/lang/Object;`, and the first call through the interface was an `AbstractMethodError`. `impl Flags.FlagStore for X` was unaffected, as a multi-segment name never took that branch.

`collectFileDeclaredTypeFqns` now seeds a `~lyriciface~<Name>` marker for every Lyric interface it declares (generic or not), the same marker idiom as `~generic~` and `~opaque~`, and `implIfaceExternDottedFqn` answers `None` for a bare name carrying it. The classification is made before any method body is lowered, so the AST path and the TIR path (`tirOrAstImplMethod` takes the flag) both get it.

## Consequences

`scripts/ci/jvm-imported-iface-impl-e2e.sh` builds a two-package fixture (an interface with a `slice[Record]` method in one package, an unqualified `impl` and a call through the interface in the other) with `--no-via-tir` and `--via-tir` and runs it.
