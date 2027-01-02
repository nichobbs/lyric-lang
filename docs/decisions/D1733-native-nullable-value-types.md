# D1733: nullable value types on native

**Status:** accepted. Closes #10629. Extends D1711.

## Context

D1711 held a native `T?` of a reference type as the reference, `null` being absent, and refused a value `T?` (`Int?`)
with N0007. dotnet and the JVM hold it boxed.

## Decision

A native `T?` of a value type is a pointer to a reference-counted box holding the value (the layout of the
one-element tuple `(T)`), or `null` when absent. Lifting a `T` boxes it; `??` and the conversion to `Option[T]` read
it out. The representation is counted and released like any heap value, as on the other targets.
