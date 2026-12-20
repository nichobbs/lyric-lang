# A method call with explicit type arguments builds in TIR (docs/70 phase 3c, D903)

## What shipped

- The checker resolves `recv.m[T](args)` as a member call and records its callee and the written type arguments (`genericArgsByNode`); the builder builds the member. `m.map[Int](5)` through an interface no longer fails with I0002.
- `tir_mono_self_test.l` pins the same impl-method instances for the explicit and inferred forms; `interface_method_generic_self_test.l` runs the explicit form on dotnet and the JVM.
