# `impl` for a generic alias of another package's type builds on dotnet and the JVM (#10516)

`impl[T] I for B[T]`, where `alias B[T] = Box[T]` names another package's type, failed on dotnet and the JVM
with T0212: the adapter pass followed only aliases without type parameters. It now substitutes a generic
alias's parameters with the arguments written.

A generic alias declared by another package had two more faults. On the JVM it failed with J0010, because the
backend registered method signatures from the file before the middle end; it now also registers the `impl`
members of the checked file. Where the consumer imported the alias but not the type it stands for, every target
rejected the `impl` (or bound a local type of that name); the alias's right-hand side is now spelled with its
declaring package.

`scripts/ci/foreign-impl-e2e.sh` covers these on all targets.
