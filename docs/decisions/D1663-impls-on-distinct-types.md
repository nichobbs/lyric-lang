# D1663: distinct types and range subtypes take `impl`s on every target (#10509)

**Status:** shipped. Owner decision, 2026-12-30.

## Decision

`impl I for D`, where `D` is a distinct type or range subtype, works on dotnet,
the JVM and native. It is not rejected.

- dotnet and the JVM: the wrapper class gets the `InterfaceImpl` (JVM:
  `implements`) and the impl's methods, as records and unions do (#9470).
- native: distinct types are erased to their underlying type, so an interface
  value holds a scalar in a `__box<T>` with per-type vtable thunks (#8010), and
  a reference-backed one (a `String`) holds the reference itself. The vtable's
  equality slot compares the underlying values.

## Why

The checker already accepted these impls and docs describe distinct types as
nominal types; rejecting them would force a wrapper record around every value
that needs an interface.
