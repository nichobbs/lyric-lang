# D1641: MSIL dependency headers are typed from the typed declarations (#8894)

**Status:** accepted; implemented. Follows D1615 and D1640.

## Context

D1640 typed the headers of the packages a build compiles from `TPackage`. The cross-assembly registration of dependencies (`registerStdlib*`, `registerRestored*`) still converted the AST types of the items, which for a restored or prebuilt package are themselves synthesised from its interface. The standard library is normally loaded as source (`D1551` reads interfaces only when no source is reachable), so it has no interface to read.

## Decision

- Dependencies have one typed declaration source per origin, indexed by `Pkg.Name` before registration (`Msil.Bridge.noteDependencyDeclsMsil`):
  - a restored or interface-backed package from `Lyric.Iface.typeDeclsOfIface` and the interface's `IfDFunc`, `IfDValue` and `IfDImpl` declarations;
  - a standard-library package loaded as source from `Lyric.Tir.Build.buildDependencyDecls`, over the symbol table of one signature check of an empty package that imports the whole library. Bodies are not built.
- Registration still walks the items for everything that is not a type (which declarations exist, visibility, annotations, asyncness, `out`/`inout` modes); only the types come from the typed declarations. A declaration missing from the index is a compiler error.
- A dependency `impl` method's parameters come from the impl's own method where it declares one, else from the interface member; its return from the interface member. A parameter of the interface is the class's `!i` where the target record has a type parameter of the same name, as before.
- The async pre-seed of stdlib signatures (`pbSeedTypeInfoItemsMsil`) still reads the AST; it goes with the remaining AST sites.
