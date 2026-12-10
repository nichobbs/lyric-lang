# D1313: the members of an `impl` of a non-generic union are called from the typed IR on dotnet (docs/70 phase 4c part 16)

**Status:** accepted; implemented. Follows D970 (the members of `impl` blocks of non-generic records).

## Decision

The callee table of the typed-IR lowering listed the members of `impl` blocks only for targets that are records of the unit, so a call of `shape.size()` for `impl Sized for Shape` (a union) was `a call of a function the code generator does not know` and every caller, and the default methods that call the member, stayed on the AST path. The classes of the unit's non-generic unions now count as impl targets: the member's registered token, parameters and result are its callee, as for a record.

## Verification

`scripts/ci/msil-via-tir/impl_union.l` (4 of 4 functions from TIR, identical output on both builds); `generic_interface_self_test.l` (a union with a default method) lowers more of its functions.

## Correction to D1312

D1312's members lowered a lambda in their body into the typed-IR lowering's closure and cell classes, which are not generic and so cannot hold a value of the class's type parameter (`generic_closure_self_test.l` caught it: invalid program, illegal field type). A lambda in a member of a generic type now makes the member a counted fallback (`a lambda in a member of a generic type`); the AST lowering hosts it in a closure class generic over the same parameters (#8284). `generic_members.l` pins the fallback (`Box.again`).
