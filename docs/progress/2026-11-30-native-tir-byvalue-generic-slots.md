# By-value implementers of an interface with generic methods (docs/70 phase 4a, N0007)

## What shipped

- A by-value record that implements an interface whose methods have type parameters of their own is no longer refused with N0007 on `--target native`. Each generic slot of its vtable is a thunk (`genericByValueThunk`, `llvm_codegen.l`): it takes the interface value's box as the erased `self`, reads the record out of the box and calls the `Tir.Mono` instance with the record and the remaining arguments, as `byValueVtableInitStr` does for the non-generic slots, which `finishGenericVtables` now builds the same way for such an implementer.
- A protected implementer is still refused with N0007.
- `llvm_self_test_n3.l` has a case with two by-value implementers (a one-field and a two-field record) reached through generic methods at an inferred and an explicit type argument, under ASan, strict mode on: exit code 43, leak-free.
