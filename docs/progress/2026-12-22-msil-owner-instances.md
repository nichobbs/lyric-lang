# MSIL typed-IR lowering: free generics called from members of generic types (docs/70 phase 4c part 24, D1425)

A call of a free generic made inside a member of a generic type at that type's parameters (`Box[T].echo` calling `ident[T]`) has an owner instance: a static method of a generic class over the owner's parameters, called through `MCallStaticGeneric`. About 25 "a call of a generic function" refusals of the census lower from TIR. Fixture `scripts/ci/msil-via-tir/owner_instances.l`.

Generic methods of interfaces (D1426): a call through an interface method with type parameters of its own boxes value-typed arguments and narrows the result, and the `impl` members are lowered with those parameters as `object`. `interface_method_generic_self_test.l` lowers 33 of 33 functions in strict mode. Fixture `scripts/ci/msil-via-tir/iface_generic_methods.l`.

Out and inout arguments of methods of generic types (D1428): the registration keeps the by-reference flags and the call passes the address of the place at the type's arguments. `byref_value_type_self_test.l` lowers fully in strict mode. Fixture `scripts/ci/msil-via-tir/generic_byref_args.l`.

`Self` results of methods of generic types (D1429): registered with `retSelf` and narrowed at the call. `impl_generic_target_self_test.l` lowers fully in strict mode. Fixture `scripts/ci/msil-via-tir/generic_self_result.l`.
