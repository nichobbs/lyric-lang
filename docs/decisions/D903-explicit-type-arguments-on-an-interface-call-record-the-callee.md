# D903 - A method call with explicit type arguments records its callee like the inferred form

**Status:** accepted, implemented in `Lyric.TypeChecker` and `Lyric.Tir.Build` (docs/70 phase 3c, §6.3; #9517, found by phase 4a part 11's census)

## Decision

1. **The checker unwraps the type application.** In a call whose callee is `recv.m[T](args)` (an `EIndex` or `ETypeApp` over an `EMember`), the member is resolved as in `recv.m(args)`: the receiver is inferred once, the method pick is made, and `calleeByNode` and `methodCallByNode` are recorded under the call's node. Before, only the bare `EMember` shape took that path, so the explicit form had no recorded callee and the builder reported I0002 "a call the checker did not resolve".
2. **The explicit arguments are the call's instantiation.** After the pick, the type arguments written on the call are resolved against the picked signature and recorded in `genericArgsByNode` (the same rule as a direct generic call: closed over the enclosing generics, none for a value-generic callee), which `instantiateMethod` already prefers over inferring them from the call's type.
3. **The builder builds the member.** `buildCall` hands `buildMethodCall` the inner member expression when the callee is type-applied and the checker recorded a method site.

## Consequences

`m.map[Int](5)` through an interface builds a `Callee.Interface` with the same type arguments as `m.map(5)`, so mono's impl-method instances (D901) and the native vtable (N0007) cover both forms. `tir_mono_self_test.l` pins the same `implMethodInsts` rows for both spellings; `interface_method_generic_self_test.l` runs the explicit form on dotnet and the JVM.
