# D1694 - A use of a `T?` other than `??` is T0276 (#10613, #10616)

**Status:** shipped. Supersedes the statement in `docs/01` §4.5 and book chapter 4 that `T?` lowers to
`Option` and that `?` works on it.

## Context

`T?` is a distinct type from `Option[T]` in the checker: the type of a host result that may be null (D435).
The backends read it only with `??`. A case pattern, `?`, a member, `==`, `println`, `toString`,
concatenation and interpolation were accepted by the checker and then failed to build (I0001, I0002, I0004).

## Decision

Each of those uses is **T0276**, at the source position. No program that built before changes. The owner has
since decided on #10617 that `T?` stays a type of its own; the conversion to `Option[T]` that goes with that
decision is a separate change.
