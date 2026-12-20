# Calls of the members of an `impl` of a non-generic union lower from the typed IR on dotnet (docs/70 phase 4c part 16, D1313)

The unit's non-generic union classes are impl targets in the callee table, as record classes are (D970). `impl_union.l` pins it in `msil-via-tir-e2e.sh`.
