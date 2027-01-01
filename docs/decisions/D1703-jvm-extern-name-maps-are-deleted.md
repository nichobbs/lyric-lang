# D1703: The JVM's extern-name maps are deleted (#8894)

**Status:** accepted; implemented.

## Context

The JVM backend kept, per package, a map from a type's written name to its Java class (its `extern type` aliases, its declared types and what its imports reached), and passed it to the call registry and code generation. Since D1625 and D1645 signatures, layouts and `impl` interfaces come from the typed IR. Only two things were still read from the maps: the enum and interface classes of the bundle, and the whole imports of restored packages, which the call registry follows.

## Decision

- The enum and interface classes come from the typed headers.
- The bridge keeps one map of each restored package's whole imports.
- The maps and everything that built them are deleted: `externSeedForFile`, `ownAwareExternTypes`, `collectExternTypesFromFile`, `collectFileDeclaredTypeFqns`, the private-name markers and the re-exported-alias pass.

## Correction to D1645

D1645 says the synthesised source of a restored package holds no `impl` blocks. It does: they are built from the package interface, and the typed headers index `impl` blocks by source position only for compiled packages, so the registry copies no signatures for a restored member-less `impl`. Its calls are linked from the typed IR and need none; `jvm-via-tir-project-e2e.sh` now calls such a method, and a restored `impl` of a host interface.
