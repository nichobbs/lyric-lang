# Generic host method results without an annotation (#10541 step 3)

The result of a generic host method is typed from the arguments that fix its
type parameters (a parameter of the type itself, or an array of it), so
`val t = Task.FromResult(41)` is a `Task<Int>` when an `extern type` names
`Task``1`, and `t.Wait()` (declared on the non-generic base) resolves. A method
whose type parameters no argument fixes that way stays T0275.
A generic host result bound to a `val` and then used reports T0275 rather than
the internal error I0002.
