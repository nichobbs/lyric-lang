# D1699: caller-side checks for `impl` method calls and the remaining interface shapes

Date: 2026-12-31
Refs: #10393, D1600, D1666 (docs/70 10.2)

Status: accepted. `Self` parameters, bare sibling calls and the interface clauses of direct `impl` calls are
implemented. The `impl`-added clauses' entry, generic interfaces, method type parameters and `impl`s from built
libraries are not yet (tracked in #10393).

## Decision

1. A direct call, from another package of the build, of an `impl` method on a value of the implementing type is
   checked at the caller. The interface's clauses are checked first, through the interface's precondition entry with
   the receiver converted to the interface, then the clauses the `impl` adds (language reference §6.1.1), through a
   private entry of its own that declaration expansion appends for them. A failure names the caller's site and the
   item that declares the clause: the interface method or the `impl` method. The call itself is unchanged, so no
   body entry and no backend support is needed, and the callee checks its clauses again, as for interface calls.
2. A call on an interface-typed value checks the interface's clauses only. The clauses an `impl` adds stay
   callee-checked, because the caller cannot know which implementation it reaches.
3. The interface entry covers the shapes D1666 left out. A generic interface or a method with type parameters gets a
   generic entry, instantiated with the interface's arguments and then the method's, with the same `where` clause. A
   `Self` parameter is typed as the interface. A bare call of a sibling method becomes a call on the receiver.
   A sibling that is not `@pure` stays an error in the clause (T0133).
4. Protected-type members keep the callee's own check: a clause that reads protected state must be evaluated
   under the lock and its barriers, which only the callee holds.

## Rejected

A uniform generic entry over `S: I` for `Self`: the interface type does not satisfy its own bound (T0108), so a call
on interface values could not instantiate it.
