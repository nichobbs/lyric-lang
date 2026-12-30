# Impls of a generic marker interface build on every target (#10491)

A generic interface with no methods could not be implemented: a single `impl Marker[Int] for Tag` failed on
dotnet (I0004) and native (N0037), and a second one at another argument collided in the adapter's name or
failed to load on the JVM. The typed IR now keeps member-less `impl` blocks, adapters are chosen by the
interface's type arguments and numbered when two share a name, and a JVM class names an erased interface once.
`scripts/ci/foreign-impl-e2e.sh` covers it on all three targets.
