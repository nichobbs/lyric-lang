# Interface impls on distinct types and range subtypes (#10509, D1663)

`impl` for a distinct type or range subtype type-checked but built on no
target. It now builds and runs on dotnet, the JVM and native, for local and
foreign (orphan rule) distinct types, with direct calls, calls through the
interface, collections, `==` and `Self` methods.
`scripts/ci/foreign-impl-e2e.sh` covers it on all three.
