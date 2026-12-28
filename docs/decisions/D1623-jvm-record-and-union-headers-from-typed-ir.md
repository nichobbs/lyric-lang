# D1623: JVM record and union headers are built from the typed IR's declarations (#8894, #8895)

**Status:** accepted; records and unions implemented, the other declarations and the signature registry follow.

## Context

D1615 makes the typed IR the backends' one source of type declarations. The JVM backend still built record and union classes, and the field-layout registry the bodies are lowered against, from AST `TypeExpr`s, resolving function-type aliases and extern names itself.

## Decision

- `jvm/codegen/07_headers.l` builds a header table from `TPackage.types` of every package of the build, read before monomorphisation, and from `Lyric.Iface.typeDeclsOfIface` for restored packages, over the one interner. Record and union classes and their layouts come from it.
- The erasure rules are unchanged and stated in that module over `Ty`: a generic record or union applied to arguments is `Object` in a signature, and its raw class in a field of its own package unless an argument is `UInt`, `ULong`, `Char` or `Byte` (#10291).
- A type with no declaration in the table is `J028`; a restored interface that cannot say how to lay its types out is `J029`.
- One behaviour difference from the AST rules: a qualified spelling of a same-package generic (`P.Box[T]` inside package `P`) was `Object` in a field and is now the raw class, because the typed IR does not keep how a type was spelled. Both verify and read the same values.

## Consequences

The protected and opaque layouts, method descriptors, the signature registry and the alias and extern-name maps still read the AST and are the next slices.
