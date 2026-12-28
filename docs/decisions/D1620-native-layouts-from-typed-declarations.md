# D1620: native record, union, protected, distinct and extern layouts come from TIR declarations (#8894 slice 3)

**Status:** accepted; partly implemented.

## Context

D1615 gives each package typed declarations. The native backend built every header from AST `TypeExpr`s and looked
type names up itself.

## Decision

- `CodegenUnit` carries `typeDecls` and `externFuncDecls`: from `Lyric.Tir.Build` for a package of the build (read
  before `Lyric.Tir.Mono`, which drops them), from `Lyric.Iface.typeDeclsOfIface` for a prebuilt library, and from a
  checker run for a file lowered directly (`unitOfFile`).
- Non-generic records, unions, protected types, distinct types, opaque types and `extern func` declarations (their
  callback types included) are laid out from those declarations. `tyToNOpt` maps a `Ty` to its LLVM type through
  `Ctx.typeKeys` (symbol id to `Pkg.Name`); it looks no name up.
- The AST declarations stay for names, default expressions, annotations and range-bound expressions, none of which
  is a type.
- A value-generic record's specialisation (`Ring__V3`) has no declaration: its layout is the generic declaration
  instantiated at the lengths its name carries, with `Lyric.Tir.instantiateTypeDecl`.
- A declaration missing from, or rejected for, a layout is a compiler bug, reported as `N0034`.
- The emitted LLVM IR is unchanged.

## Still on the AST, with the native alias pass until then

- Generic instantiation and by-value classification, interfaces and vtables, function signatures (a prebuilt
  library's included), and `impl` targets, whose AST spelling names the methods and the reachability keys.
