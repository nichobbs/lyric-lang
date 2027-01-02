# D1706: the `where` bounds of a record, protected type, union or `impl` apply

**Status:** accepted. Closes #10698. Extends D1725, which did the same for a method's own bounds.

## Context

The checker read a method's `where` clause but not the one on the enclosing declaration, so a method that relied on it
passed the check and then failed to build (I0002).

## Decision

- The bounds are in scope in the declaration's method bodies.
- A record, exposed record, protected type or union checks them where a value is constructed (T0108).
- A bounded `impl` is conditional: it applies to a use only when the target's type arguments meet the bounds. This holds
  for its method calls, for conversion to the interface and for a `where T: Iface` bound. A type argument that is itself
  an open type parameter is not refused, as for a function's bounds.
