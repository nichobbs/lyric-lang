# An interface's `where` bounds reach its methods (#10707)

A method contract or default body of a generic interface is now checked with the interface's `where` bounds in scope,
so an operator the bounds promise is accepted. The interface's own `where` clause is also checked where it is
declared (T0050, T0051).
