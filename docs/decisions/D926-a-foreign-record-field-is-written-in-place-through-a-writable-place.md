# D926 - A foreign record's fields are written in place through a writable place

**Status:** accepted, implemented in `Lyric.ModeChecker` and `Lyric.TypeChecker` (docs/70 phase 3c; #9535 and #9536, found by phase 4a part 14 moving `llvm_c_abi_self_test.l` to the bridge pipeline)

## Decision

docs/01 (the `var` fields paragraph, decided in #9008) already says "A `foreign record` is exempt (its in-place writes are judged by T0180)": a foreign record is a C struct written in place through a `var` binding, and the type checker refuses a `var` on its fields (T0178's neighbour). Two checks did not follow it, which left an in-place write with no accepted spelling:

1. **V0015 (#9536).** The mode checker's per-file V0015 pass read each field's own `var` flag, so `d.w = 100` on a foreign record held in a `var` was "cannot reassign immutable field", while declaring `var w` is refused. The pass now reads every field of a `foreign record` as writable (`recordFieldMutabilityMap`), as the type checker's own V0015 (`checkNonVarFieldWrite`) already did; T0180 judges the write.
2. **T0157 (#9535).** `d.flags[1] = 9u8` asked whether the array field `flags` is a `var` field, which a foreign record's field never is. `placeClass` now classifies a field of a foreign record as writable exactly when its receiver is a writable place, so the element write follows the rule T0180 applies to the field write: a `var` local or an `inout` parameter is accepted, an `in` parameter or a `val` is still refused.

## Tests

`modechecker_self_test.l`: a field write on a foreign record in a `var` local and an `inout` parameter is not V0015, an ordinary record's non-`var` field still is. `typechecker_self_test.l`: an element of a foreign record's array field is written through a `var` local and an `inout` parameter, and refused through an `in` parameter or a `val`.
