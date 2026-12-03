# D992 - An opaque type is a reference to its class in the JVM TIR lowering (docs/70 phase 4b, slice 29)

**Status:** accepted and implemented.

## Context

About 2,700 of the JVM fallbacks of `--via-tir` name a type of another package or of `Std` the lowering could not lay out (`Std.String::StringBuilder`, `Grpc.Types::GrpcChannel`). Most of them are `opaque type`s: the code generator emits a class whose fields are private behind `$name` accessors and registers it as opaque, and `recordClassOf` refused it, because a record's construction and field access need a layout.

## Decision

1. **The type of a value is a reference to the class, whatever the package.** `jvmTyOf` maps a `TNamed` that names an opaque type the code generator emits (`lookups.isOpaque(Pkg/Name)`, no type arguments) to `JRef(Pkg/Name)`, so a local, a parameter, a result, a field or a function argument of that type lowers. Construction by `Type(...)` and a field read or write on an opaque type still fall back (`recordClassOf` does not name it): they go through `$name` accessors and the type's own package, a later slice.
2. **The call of a function or method is not changed**: it resolves through the registry of the package that declares it, as for any call into another package.

## Tests

`scripts/ci/jvm-via-tir/opaque.l`, run both ways by `jvm-via-tir-e2e.sh` with every function lowered from TIR: `StringBuilder` as a local, a parameter and a result.
