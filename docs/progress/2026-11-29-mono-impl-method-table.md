# `Tir.Mono` impl-method table for interface methods with type parameters (docs/70 phase 3c, D901)

## What shipped

- `Lyric.Tir.Mono` instantiates each impl's generic method for every `(interface method, closed type arguments)` called through the interface, to a fixpoint, and returns the rows as `MonoResult.implMethodInsts` for the native vtable (N0007).
- `tir_mono_self_test.l` covers the rows and the fixpoint.
