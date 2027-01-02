# Generic interfaces and method type parameters are checked at the caller (#10393, D1699)

A cross-package call through a generic interface, or of an interface method with type parameters, now checks the
interface's `requires:` at the caller, whether it is made on an interface value, from a generic function or on the
record. The clauses are held in a generic entry over the interface's type parameters and then the method's, with
both `where` clauses.

Still callee-checked: generic `impl`s, the clauses an `impl` of a generic interface or a method with type
parameters adds, interfaces with value parameters, and generic entries of built libraries.

Found on the way: a generic interface's method contracts are type-checked without the interface's `where` bounds
(#10707).
