# D1640: MSIL signature, protected and value headers are typed from the typed declarations (#8894)

**Status:** accepted; implemented. Follows D1615.

## Context

Records, unions, opaque and distinct types of the build's own packages took their field headers from `TPackage.types`; protected types, function and method signatures, module values and wire bindings were still re-resolved from the AST.

## Decision

- The signatures come from the typed declarations of the build's own packages, recorded before monomorphisation: functions by `Pkg.name/arity`, `impl` members by `Pkg.Owner.name/arity`, `extern func`s by name, members of a type from its `TTypeDecl`, module values and wire members from `TModuleVal` and `TWireMember`. A declaration missing from the index is a compiler error, not an AST fallback.
- `Self` in an interface or `impl` signature stays `object` (#6434). The typed IR names the implementing type, so the AST spelling decides the erasure.
- An `extern func`'s callback and `NativeUserdata` parameters are `NativePtr[Byte]` in the header, as `pipeCBindingsToFuncs` rewrites them.
- A `ValueTask` of a host class in a return type, or in the result of an `@externTarget` delegate parameter, is the closed value type.
- A per-length class of a value-generic protected type, which only the AST specialises, is the generic declaration with its lengths substituted (`Lyric.Tir.instantiateTypeDecl`), its type parameters still the class's own.
- The AST typing stays for declarations the lowering adds (lifted lambdas, `__val_init_` methods, C callback trampolines) and for dependencies, which have no typed declaration until they are read from interfaces.
