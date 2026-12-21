# D1549: what the checker still reads from the contract metadata stays until the interface records a package's imports (docs/70 phase 5b, item 4 of D1541)

**Status:** accepted; records why each remaining read stays and what moving it needs. No code changes, so the docs/70 status and the tier status in `docs/10-bootstrap-progress.md` are unchanged. Follows D1541 and D1542; no interface format changes are made or scheduled by this decision.

## The reads that remain

After D1541, `Lyric.Pipeline.pipeRestoredCheckerItems` builds a restored dependency's declarations from its package interface. Three groups of reads about a dependency still come from the contract metadata (`RestoredPackages`, `Lyric.ContractMeta`):

1. **Imports, whole imports, selective imports and re-exports** (`ImportedPackage.imports`, `wholeImports`, `selectedImports`, `reexports`, built by `pipeRestoredImportNames` and its three siblings in `msil/bridge.l` and `jvm/bridge.l`).
2. **Aspects, wire and config templates, scope declarations** (Q-TIR-006, D1186).
3. **The two packages whose defaults the interface cannot record** (`Lyric.Tir.Build`, `Lyric.Msil.TirLower`: a default the codec does not record, `IfaceItems.defaultsCarried` false), read from the contract metadata with their default thunks (D1542).

## Decision

1. **Imports and re-exports stay.** Three consumers read them: `symTableSetScope` and `symTableRegisterPackageImports` resolve the names inside a dependency's own signatures under its import scope (`typechecker_checker.l`); `Lyric.Resolve`'s `depScopes` builds a file scope from them (`resolve_driver.l`); `pipeReexportClosure` and the pkg-type-target tables in `pipeline.l` follow whole and selective imports to map the record names a consumer sees through them. The interface records a package's re-exports only (`Iface.reexports`), not its imports. Moving this read to the interface needs the interface to record, per package, its whole imports, its selective imports and its re-exports in source order. That is a format change, and the owner schedules the next format bump (D1544); this decision does not ask for one. When one is made, this list is part of it, and the three consumers read the interface for a package that has it, as D1541 does for declarations. The items the checker builds from an interface already spell a dependency's types by qualified path (D1541 item 3), so the scope matters to the contract-metadata path alone; a consumer of an interface-only package could drop it, and the format addition above is what lets that be checked package by package.
2. **Aspects, wire and config templates and scopes stay.** The interface carries their typed IR, but the weaver (`Lyric.Weaver`), `Lyric.WireExpand` and the config expansion consume source declarations, not TIR. Moving them means porting each expander to TIR (Q-TIR-006), which is phase 6 or later work and not an interface-format question. Until then a library that declares them keeps its contract metadata.
3. **The two default-bearing packages stay** read from the contract metadata and their thunks. They are compiler packages, so no ecosystem consumer depends on this; the count is visible in `lyric interface census` (113 of 115 compiler packages read from the interface in the run of 2026-12-21).

## What this leaves for phase 5c

Phase 5c deletes `ContractMeta*` and `RestoredPackages` synthesis. It cannot until items 1 and 2 above have moved, so the interface-side import record (item 1) belongs to the first format bump after D1544, and the TIR consumers of item 2 are a precondition of the deletion. The coordinator is told before 5c starts.
