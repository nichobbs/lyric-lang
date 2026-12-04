# D1026 - The JVM TIR lowering reads the fields of an opaque type inside its own package (docs/70 phase 4b, slice 35)

**Status:** accepted and implemented for a field read; a construction, a `copy` and a field assignment of an opaque type are still fallbacks.

## Context

The AST path stores the fields of an opaque type privately as `$<name>` and reads them through `$<name>()` accessor methods (J3 M-3). D992 lowered an opaque type of another package as a reference to its class, but every read of one of its fields in the declaring package fell back, because `recordClassOf` deliberately does not name an opaque type. `Std.Http` declares `Url`, `HttpRequest` and `HttpResponse` as opaque types, so 29 of its functions fell back on a field read alone.

## Decision

1. **A field read of an opaque type declared by the unit is `invokevirtual $<name>`** on the class, with the layout the code generator registered for it. A `Byte` field is masked after the read as for any other field (D1024).
2. **A type of another package stays opaque.** The accessor is private to the package that declares the type, so the read lowers only when the class is in the unit's own package.
3. **A construction, a `copy` and a field assignment still fall back.** A construction runs the type's invariant check, which the TIR path does not yet build for an opaque type; the writes go through setters the lowering does not name.

## Tests

`scripts/ci/jvm-via-tir/ownopaque.l`, run both ways by `jvm-via-tir-e2e.sh`: a `String`, an `Int` and a `Byte` field read through an accessor, the one fallback being the construction. `Std.Http` goes from 41 to 52 of 74 functions lowered.
