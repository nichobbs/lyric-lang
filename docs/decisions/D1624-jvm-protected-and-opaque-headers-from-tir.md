# D1624: JVM protected and opaque headers are built from the typed IR's declarations (#8894, #8895)

**Status:** accepted; implemented.

## Context

D1623 moved record and union headers. Protected and opaque classes, their field-layout registry entries and the set of opaque classes (whose fields are read through accessors) still came from AST `TypeExpr`s, extern-name seeds and the `~opaque~` pseudo-entries.

## Decision

- Protected and opaque fields and layouts come from the header table. Their erasure is unchanged and differs from a record's in one rule: a generic record or union of the same package applied to arguments is `Object` (`jvmDataFieldTy`).
- A value-generic protected type has one class per value (`Ring__V3`), which no declaration names. Its header is the generic declaration instantiated with the values read from the class name (`jvmProtectedHeader`), while the middle end still names those classes. A name that does not fit its declaration is `J030`.
- The opaque classes are the header table's opaque types with a representation; `collectFileOpaque`, `addSeededOpaqueClasses` and the `~opaque~` pseudo-entries are deleted.

## Consequences

An opaque field declared `Unit` is stored as `Object`, as a record or protected field is; it previously got a `V` field descriptor, which no JVM loads. Method descriptors, the signature registry and the alias and extern-name maps are the next slices.
