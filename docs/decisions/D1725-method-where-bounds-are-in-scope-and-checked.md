# D1725: a method's `where` bounds are in scope and checked at calls (#10681)

**Status:** accepted; implemented.

## Context

A method's `where` clause was parsed and then dropped: every method signature the checker recorded had no bounds.
A call of a bound's method in a record, `impl` or default method was rejected (T0197), an unknown constraint on a
method passed unreported, and a call that did not satisfy a method's bound was accepted.

## Decision

1. A method's signature carries its `where` bounds. They are in scope in its body and its contract clauses, and are
   checked at each call, through the type or the interface, as a function's are (T0108).
2. An `impl` method without a `where` clause takes the interface method's bounds, matched to its type parameters by
   position, so an implementation does not have to repeat them.
3. An `impl` method may not declare a bound the interface method lacks (T0281). A caller through the interface
   could not meet it, and the body would call members the argument does not have.

## Consequences

Code that called a method with an argument its bound excludes is now rejected. Bounds on the enclosing record's or
`impl`'s own type parameters are still not read (a separate issue).
