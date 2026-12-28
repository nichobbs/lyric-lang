# D1615: backends read type declarations from the typed IR (docs/70 phase 4, #8894)

**Status:** accepted; declarations implemented, backends to follow.

## Context

Function bodies are lowered from the typed IR, but each backend still builds classes, fields, tokens and layouts from AST `TypeExpr`s, which is why they need `Lyric.TypeAliasResolve`, alias tables and extern-name maps. `TPackage` had no type-declaration record.

## Decision

- `TPackage` carries `types`, `externFuncs` and `configs`. `Lyric.Tir.Build` builds them for the package being compiled; `Lyric.Iface` (`typeDeclsOfIface`) builds the same records for a dependency, so a backend has one declaration input. `Lyric.Iface` stays a format for exported surfaces.
- Names in spliced aspect and wire template nodes resolve in the file their span names; nothing is rewritten.
- Monomorphisation does not rewrite `types`: it would request instances nobody uses. A backend maps a generic declaration to an instance with `Lyric.Tir.instantiateTypeDecl`, a temporary home until the monomorphiser emits them (#10408).
- `@asyncLocal` values are not yet in `TPackage`; the MSIL backend slice adds them.
- The interface format is unchanged: native destructors and libraries stay in the prebuilt record.
