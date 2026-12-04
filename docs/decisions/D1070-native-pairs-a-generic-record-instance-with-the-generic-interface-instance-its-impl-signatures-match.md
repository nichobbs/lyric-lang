# D1070: native pairs a generic record instance with the generic interface instance its impl signatures match

Status: accepted (docs/70 phase 4a, #8613; follows D1016).

## Context

D1016 builds the vtable of a generic record or union instance that implements an interface through `impl[T] I for R[T]` where the instance is registered, so an upcast lowers from TIR. It left out the instances of generic interfaces (`Holder<i32>`): the AST path's `genericImplVtable` reads the impl by the interface's bare name, so pairing `Box[Int]` with every instance of `Holder` would give `Holder<String>` the slots of `Box[Int]`. An upcast of `Box[Int]` to `Holder[Int]` (`genericifaces_generic_impl.l`) therefore stayed on the AST path.

## Decision

An instance of a generic interface is paired with a generic record or union instance only when each method of the impl, specialised at the instance's type arguments, has the interface instance's parameter and return types. `Box[Int]` is paired with `Holder<i32>` and not with `Holder<String>`; where the signatures do not mention the type parameter, both pairings are built and the one never upcast to is unused.

## Consequences

`scripts/ci/native-via-tir/genericifaces_generic_impl.l` lowers all its functions from TIR.
