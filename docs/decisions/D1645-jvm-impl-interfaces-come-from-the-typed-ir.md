# D1645: The JVM reads the interface of an `impl` from the typed IR (#8894)

**Status:** accepted; implemented.

## Context

The checker resolves the interface every `impl` block names and records it on the `TImplDecl` row. The JVM backend resolved it a second time from the written name, through its extern-type maps, in three places: the class header, the host-interface test of an impl member's signature and the signatures a member-less impl copies from its interface. Each had its own rules for a qualified name, a re-export and a generic interface, and each had had a defect (#7791, #9069, #9428).

## Decision

- `addJvmPackageSigs` indexes the `impl` rows of every package by source position, and `jvmImplIface` returns the interface's class and whether it is a host interface. Blocks the compiler synthesised at one position are told apart by the interface's written name.
- Code generation and the call registry read only that. A compiled package with no row for an `impl` is `J032`. A package the build does not compile has no typed IR and nothing calls it, so the registry copies nothing for it. The synthesised source of a restored package holds no `impl` blocks.
- `implIfaceExternDottedFqn`, `implIfaceClassJvm`, `constraintRefToJvmClass`, `reexportedIfaceClassJvm` and the `~iface~` and `~lyriciface~` markers are deleted.

## Not covered

The extern-type maps (`externSeed*`, `ownAwareExternTypes`), `spellImportedAliases` and the `BareFuncRef` use stay: the call registry and wire initialisers still read them (#8894).
