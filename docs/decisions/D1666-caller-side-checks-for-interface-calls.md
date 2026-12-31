# D1666: calls through an interface are checked at the caller

Date: 2026-12-31
Refs: #10393, #8616 (docs/70 10.2)

Each method of a `pub` interface with a `requires:` gets a precondition entry
`__lyric_ipre_<Interface>__<method>(value, args, site)` in the interface's package. A call of that method on a
value of the interface type, from another package of the build, runs the entry and then dispatches as before. The
implementation's checked entry is unchanged, so the clauses it adds are still checked there.

The entry holds only the interface's clauses and is a function over the interface value, so it is not made for a
generic interface, a method that mentions `Self` beyond its receiver or has type parameters, or a clause that
calls a sibling method bare or a method that is not `@pure`. Those keep the callee's check alone.
