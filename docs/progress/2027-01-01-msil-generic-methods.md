# Methods with their own type parameters are generic CLR methods (#9555, D1676)

An interface, default, `impl` or record method with type parameters of its own is emitted as a generic method on
`--target dotnet` and called through a MethodSpec, so `Option[U]` and `List[U]` results are the caller's instantiation.
Closures inside such a method are hosted on classes generic over those parameters, and `await` of such a method through an
interface works. Tests: `interface_method_generic_self_test.l` and `generic_interface_restored_self_test.l`.
