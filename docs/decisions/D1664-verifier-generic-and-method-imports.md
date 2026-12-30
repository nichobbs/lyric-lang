# D1664: imported generic records, and methods of records read from an interface

Date: 2026-12-30
Refs: #10383, #8616 (docs/70 10.3)

Extends D1631, D1633 and D1660.

An imported record with type parameters is modelled as the parametric datatype a record of the proved package
already is. A value parameter keeps it unmodelled. A callee's signature may apply a named type to admitted
types; the applied name must itself be one the caller's scope resolves to the same declaration, and a type
applying a mutable record counts as holding it.

A record read from a package interface carries its methods into the proof as source declarations over `self`,
admitted by the same rules as a method read from source. A method the interface cannot express (a
precondition with no source equivalent, an `async` method or generator) keeps the whole record unmodelled, so no
call of a method loses its precondition. Its `ensures:` is dropped for a proof-required caller unless the method
is proven or an axiom, the rule imported functions follow (docs/70 10.3).
