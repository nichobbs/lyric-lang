# D1676: MSIL emits a method with type parameters of its own as a generic method (#9555)

**Status:** accepted; implemented. Supersedes D1426.

## Context

D1426 erased a method's own type parameters to `object` in the interface slot, the `impl` and the record method, and
converted at the call. A scalar result could be unboxed there, but a container of the parameter could not: the callee built an
`Option<object>` or a `List<object>` and the caller bound an `Option<int>` or a `List<int>`. Converting at the call would copy
a `List`, which changes what the two sides see after a mutation. Specialising per call needs a slot per type argument on
the interface, which a compiled library cannot add for its consumers.

## Decision

1. On `--target dotnet`, a method with type parameters of its own in an interface, a default method, an `impl` or a record is
   a generic MethodDef: the `GENERIC` calling convention, one GenericParam row per parameter, and `!!i` in its signature and
   body. A call instantiates it at the checker's type arguments through a MethodSpec, also on the closed TypeSpec of a
   generic interface, and a restored or standard-library member reference carries the same generic signature.
2. A lambda inside such a method is hosted on a closure (or cell) class generic over the owner's parameters followed by the
   method's, instantiated at `!i` and `!!i` where it is created.
3. Free generic functions stay monomorphised, and an in-body method with its own parameters of a generic record stays an
   instance per closed call (D1320, D1485). JVM and native are unchanged.

## Consequences

The slot signature of an interface method with its own type parameters changes, so a `.NET` library that exposes one and was
built before this change cannot be used by a newer build, and the reverse. No public interface of the standard library, the
in-tree libraries or `lyric-ecosystem` declares such a method. A method type argument of `Unit` is refused.
