# A direct call of a dependency's generic `impl` method (#10484)

`boxed.get()`, where `impl[T] Holder[T] for Box[T]` is declared by another package, now builds on every
target (it failed with I0002). The checker records the type parameters of every generic `impl`, dependencies
included (`SymbolTable.implParams`), so the IR builder instantiates the member from the receiver's type
arguments; the member is recorded from its declaration, and `--target dotnet` finds it on the type's class.
`scripts/ci/foreign-impl-e2e.sh` covers it on all three targets.
