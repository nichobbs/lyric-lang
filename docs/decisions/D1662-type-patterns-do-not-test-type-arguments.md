# D1662: a type pattern cannot test type arguments (#10487)

**Status:** shipped. Owner decision, 2026-12-29.

## Decision

A type pattern `x is T`, where `T` has type arguments and is not the scrutinee's
own type (nullability aside), is **T0269** on every target. This includes a
scrutinee whose static type would imply the arguments (`Holder[String]` tested
for `Box[String]`).

## Why

The checker accepted such patterns and no backend implemented them: dotnet
reported I0004, native did not lower it, and the JVM, which erases type
arguments, matched another instance or another type and threw
`ClassCastException`. Supporting them needs run-time type arguments on the JVM.
Allowing only the implied cases would need each backend to test the base type,
which none does today. The rule can be relaxed later without breaking code.
