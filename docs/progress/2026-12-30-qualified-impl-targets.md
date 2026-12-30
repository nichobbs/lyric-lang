# A qualified or aliased `impl` target on dotnet and the JVM (#10490)

`impl I for Pkg.T`, and `impl I for A` where `A` is an `alias` of a type (another package's included), now build on
`--target dotnet` and `--target jvm`; both failed with no typed body for the member. An alias is resolved before the
target is classified as local or foreign, and both backends key the members by the target as written.
`scripts/ci/foreign-impl-e2e.sh` covers the spellings. Native still resolves a qualified target by its last segment
when the package declares a type of that name (#10499).
