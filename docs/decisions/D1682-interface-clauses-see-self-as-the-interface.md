# D1682 - An interface clause sees `self` as the interface (#10566)

**Status:** shipped.

## Context

An interface method's `requires:`/`ensures:` was checked once with `self` left
as `Self`, so `self.floor()` resolved to nothing and no implementation that
inherits the clause could build it.

## Decision

The clause is checked like a default method's body: `self` (and `Self` in the
signature) is the interface, so a method call binds to the interface method and
dispatches to the implementation's at run time.  Where an `impl` member builds
the inherited clause, the builder upcasts its concrete receiver to the
interface.

A bare call `m()` in such a clause, where the interface declares a method `m`,
means `self.m()`.  The method wins over a free function of the same name, with
no ambiguity diagnostic (the rule `impl` bodies already follow, #6489, and the
one `lyric prove` already applied, #8231); `Pkg.m()` calls the free function.
The checker previously resolved the bare name to the free function, so a clause
whose method is not `@pure` now draws T0133.
