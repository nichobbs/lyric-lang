# `impl` for a generic alias of another package's type builds on dotnet and the JVM (#10516)

`impl[T] I for B[T]`, where `alias B[T] = Box[T]` names another package's type, failed on dotnet and the JVM
with T0212: the adapter pass followed only aliases without type parameters. It now substitutes a generic
alias's parameters with the arguments written. A generic alias declared by another package built on dotnet but
failed on the JVM (J0010), because the JVM backend registered method signatures from the file before the
middle end; it now also registers the `impl` members of the checked file.
`scripts/ci/foreign-impl-e2e.sh` covers both kinds of alias on all targets.
