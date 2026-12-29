# D1661: an `impl` for a built-in type is rejected (#10462)

**Status:** shipped. Owner decision, 2026-12-29. Narrows D1657.

## Decision

`impl I for T`, where `T` is a type the language builds in (a primitive, `String`
included, a slice, an array, a tuple, a function type or a nullable, also through
an `alias`), is **T0268** at the `impl` on every target, whichever package
declares `I`. To give such a value an interface, declare a record that holds it and
implement the interface for that. (An `impl` for a distinct type is not
covered here; it does not build yet, #10509.)

## Why

The checker accepted such an `impl` and let it satisfy a `where T: I` bound, and
every backend then failed. Making it work needs interface boxing of primitives on
three backends and a rule for structural types, with no program using it. The
restriction can be relaxed later without breaking code.
