# A slice passes as a host collection interface (#10542, D1680)

`val names: Names = words`, with `Names` an `extern type` of a collection interface, was T0060, and an auto-FFI
argument T0120. Both work on .NET and the JVM; see D1680 and the language reference, section 11.
On .NET, passing the alias-typed value itself on to an overloaded host method (`String.Join(",", names)`) does not resolve yet (#10541).
