# D1647 - `==` on interface values uses the value's own equality

**Status:** accepted, implemented (#10440)

## Context

docs/01 said nothing about `==` on two values of an interface type. `--target jvm`
called the implementing value's `equals` (structural for a value record),
`--target dotnet` compared references, `--target native` rejected it, and a
generic interface failed with `I0004` on .NET.

## Decision

The owner's ruling: two interface values are equal when they hold the same
concrete type and that type's `==` says they are equal. A value record compares
field by field, a record with a `var` field or declared `ref record` by identity
unless it derives `Equals` (D157, D164), a union structurally, a protected or
opaque type by identity. Values of two different concrete types are never equal.
Generic interfaces follow the same rule.

## Consequences

- The relation is the same as for a value compared inside a record, a `List` or
  a generic function (D172).
- Native keeps an equality slot in every interface vtable, so its codegen ABI
  version is 2 and a prebuilt library built for version 1 is rejected (B0067).
