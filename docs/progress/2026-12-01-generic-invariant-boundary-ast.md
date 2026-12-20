# Generic invariant types are checked at the public boundary on dotnet and the JVM (docs/70 phase 3c, D957)

## What shipped

- A generic invariant type is checked at a public function's entry, `inout` exit and result on `--target dotnet` and `--target jvm`, `readCell[T]` (a generic function in another package) included (#9466).
- Both bridges specialise another package's generics from their elaborated forms, for the packages of a bundle and through contract metadata; the JVM project path now hands siblings' generics to mono (#9484's second half).
- JVM: a field write through an `inout`/`out` generic record parameter no longer fails with `NoSuchFieldError` on `Object`.
- `examples/invariant-boundary` runs the four generic cases on both targets; `generic_record_var_field_self_test.l` pins the JVM fix.
