# D1309: a plain assignment to a range-typed local lowers from the typed IR, naming the variable recorded at its declaration (docs/70 phase 4c part 16)

**Status:** accepted; implemented. From the 4c part 15 inventory (#8613): `rangearith`, the assignment `c = c + 1` to a refined local, whose subject needed the local's name.

## Decision

D1281 types arithmetic on a range-typed operand as the underlying type and has the builder wrap the assigned value in a `CvRangeCheck` to the place's type, so the lowering needs no hazard check for the arithmetic. The panic text of the AST path names the variable (`RangeViolated: <package>.<function> <name> must be in <range>`), and a `CvRangeCheck` carries no subject. The builder does not record one (D1281), and none is needed: a `var` is declared by `TsVar`, whose `LocalDecl` has the name, and an assignment names a local by id.

`LamState.names` records each `var` of the body being lowered at its declaration; `lowerAssign` of a plain assignment to a local reads it and checks the value with the declaration's subject (`lowerExprChecked`, the path a `var` initializer already takes). `refinedHazard` now refuses only the cases that stay on the AST path: a compound assignment to a refined local, an assignment to a refined field or element, and a refined parameter or result. An assignment to a refined `var` declared outside the body being lowered (a lambda assigning a captured variable) fails with a reason instead of skipping the check.

## Verification

`scripts/ci/msil-via-tir/rangearith.l` is a `check_fixture` of 5 of 5 functions from TIR: the fourth increment of a variable in `0 ..= 3` and an assignment of a parameter panic with the AST path's message, identical on both builds.
