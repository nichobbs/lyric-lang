# Caller checks for `Self` parameters and bare sibling calls (#10393, D1699)

A call through an interface of another package now checks the interface's `requires:` at the caller when the method
has a `Self` parameter or a clause calls a sibling method bare. The message prints the clause as written.

An inherited interface clause that read a `Self` parameter failed TIR verification (I0003) in every `impl`; the
read is now the interface upcast. The same applies to `self` and `Self` parameters in clauses carried from a built
library's interface.

Still callee-checked: generic interfaces, methods with type parameters, direct `impl` calls, record methods and
generic functions of built libraries.
