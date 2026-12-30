# D1659: on dotnet the members of a foreign `impl` for a generic type are owner instances (#10477)

**Status:** shipped.  Lifts the gap D1658 recorded; `I0044` was not released in a
tagged build and is not used.

## Decision

`Box<T>` is reified on dotnet, so a static method over it needs type parameters.
The members of `impl[T] I for Box[T]`, for a `Box` of another package, are
emitted as static methods of a `__TirOwner_<n>` class generic over the `impl`'s
parameters, as the methods of a generic type are (D1425).  The class's owner is
the symbol the member's own signature names its parameters by.  The adapter's
forwarder passes its own class parameters; a caller outside the class passes the
call's type arguments.
