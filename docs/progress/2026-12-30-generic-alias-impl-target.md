# `impl` for a generic alias of another package's type builds on dotnet and the JVM (#10516)

`impl[T] I for B[T]`, where `alias B[T] = Box[T]` names another package's type, failed on dotnet and the JVM
with T0212: the adapter pass followed only aliases without type parameters. It now substitutes a generic
alias's parameters with the arguments written. `scripts/ci/foreign-impl-e2e.sh` covers it on all targets.
