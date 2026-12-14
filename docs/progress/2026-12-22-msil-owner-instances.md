# MSIL typed-IR lowering: free generics called from members of generic types (docs/70 phase 4c part 24, D1425)

A call of a free generic made inside a member of a generic type at that type's parameters (`Box[T].echo` calling `ident[T]`) has an owner instance: a static method of a generic class over the owner's parameters, called through `MCallStaticGeneric`. About 25 "a call of a generic function" refusals of the census lower from TIR. Fixture `scripts/ci/msil-via-tir/owner_instances.l`.
