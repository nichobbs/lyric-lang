# D1541: the checker reads a restored dependency's declarations from its package interface when it can (docs/70 phase 5b, the checker switch)

**Status:** accepted; implemented on MSIL and the JVM. Follows D1542, D1171-D1173 and D1229. Native has no restored dependencies (a native build compiles its dependencies from source), so it is not touched.

## Decision

1. `Lyric.Pipeline.pipeRestoredCheckerItems` gives the checker of a project build the items of each restored dependency: built by `Lyric.IfaceItems.checkerItemsOfBytes` from the package interface the dependency embeds (`Lyric.Interface.<Pkg>` in an assembly, `META-INF/lyric/<Pkg>.lyri` in a JAR), else the contract metadata's synthesised source. The MSIL front end (`projectFrontEnd`) and the JVM front end (`jvmProjectFrontEnd`) register the interfaces of the restored artifacts once, build the items from them, and hand the same store to the checks and builds of the project's packages (`ProjectFrontEnd.restoredIfaces`, `JvmProjectFrontEnd.restoredIfaces`), which used to register them again.
2. An interface is read only when it is format 10 or later (older ones carry no attributes: no source order, flags or extern names), decodes, and every parameter and field with a default carries it as typed IR (`IfaceItems.defaultsCarried`). A package the seed built, or one with a default the interface cannot record (`defaultCarriable`), is read from its contract metadata as before: the thunk of D1542 is what carries that default. `lyric interface census` prints, per package and in its summary line, how many packages a consumer reads from their interface.
3. The items name the types of another package by their qualified path, as the contract metadata does (D333: a dependency's signatures resolve a qualified name whatever the dependency's imports look like), except `Std.Core` and `Std.Collections`, which the contract names bare; and the extern types by the declared names of the standard library's source (`pipeInterfaceExternNames` reads them from the loaded packages and the registered interfaces).

## What the census did not show, and the three fixes

`lyric interface census` compares declarations as normal-form text with qualifiers dropped, and it was at parity over the compiler bundle, which has no interface default method, no overloaded record method and no lifted method of a generic record. Restored-dependency fixtures (`scripts/ci/msil-via-tir-restored*`) found what it could not:

- **Default methods.** An interface member declared with a body is `IMFunc`, not `IMSig` (the interface records it as `inBody`); the census shape now distinguishes the two (`= _`).
- **`Self`.** A receiver of type `Self` is `TSelf`, not a reference to a type called `Self`.
- **Overloads.** The checker identifies a member by the span of its declaration; items with the same span were one declaration, so a second overload replaced the first. Each item takes a span from the declaration's position in the package (`declSpan`); it names no real source position.
- **Key spelling.** A DefPath key spells the parameter types as the producer's checker spelled them (a lifted `func Box.set` names its receiver `ByrefLib.Box[T]`), and a consumer derives a dependency function's key from the items' spelling. `respelledParams` takes each parameter's type from the key's own list when the types alone would render differently, and the carried lookups (`readCarriedBody`, `readCarriedDefault`, `paramDefaultWithEntries`, `readCarriedValueTy`) compare keys without package qualifiers (`Lyric.Iface.sameKey`) so an interface of the previous format, or a key one side qualified and the other did not, still finds its declaration.

## What still comes from the contract metadata, and why

The imports, whole imports, selective imports and re-exports of a dependency (`Contract.imports`, `wholeImports`, `selectedImports`, `reexports`): the interface records only the re-exports of the package, and the checker resolves a dependency's own signatures under its import scope (`symTableSetScope`). Aspects, wire and config templates and scope declarations (Q-TIR-006, D1186): the interface carries their TIR but the weaver and `Lyric.WireExpand` still consume source. The registries of the MSIL and JVM code generators (D1529) and the AST generic bodies (`generic_carry.l`, #10237) are read from the synthesised source until phase 5c and item 3 of this phase. Nothing is deleted by this decision.

## Verification

`iface_items_self_test.l`, `restored_checker_items_self_test.l`, `scripts/ci/iface-census.sh`, and the restored and cross-package e2e scripts (`msil-via-tir-restored*`, `interface-embed`, `tir-foreign-defaults`, `generic-opaque-restored`, `unit-lambda-cross-package`, `protected-default-args-restored`, `derive-json-cross-package-jvm`, `crosspackage-restored-generic-values`, `prove-imported-interface`, `msil-via-tir`, `msil-via-tir-project`, `jvm-via-tir`).
