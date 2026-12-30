# D1674 - Writes to public instance fields of host classes (#9164)

**Status:** shipped; completes the field write D478 left to the backends.

## Context

D478 made the typed IR build `recv.name = value` against a public instance field as an `Extern` call with `kind = HMFieldSet`. Neither backend lowered it.

## Decision

- MSIL stores with `stfld`, after the same value conversion a property setter gets; a generic owner's field is referenced through the receiver's closed TypeSpec. JVM stores with `putfield`.
- The build fails for a field that is not public, is `readonly` or `final`, is a `const`, or is static, and on MSIL for a value-type receiver: the lowering holds a copy of the struct, so the write would be lost (a property setter on a value type is refused for the same reason).
- A static field write stays refused on both targets. The .NET base class library and `java.base` declare no public mutable static field to bind or test against.
