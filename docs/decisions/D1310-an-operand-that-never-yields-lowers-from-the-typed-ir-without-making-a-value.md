# D1310: an operand that never yields lowers from the typed IR without making a value (docs/70 phase 4c part 16)

**Status:** accepted; implemented. From the 4c part 15 inventory (#8613): `CvFromNever`; also the dotnet side of #9874.

## Decision

The builder wraps an operand of type `Never` (a call of a `func f(): Never`, `panic`, a `return`) in `XConvert(CvFromNever)` where the language wants a value of a type: a branch of an `if` or `match` whose value is used, a `val` initializer, an argument, a condition. 4c part 15 lowered it as the operand followed by a dummy value of the target type, which gave join points an operand that never arrives (`ifBranchesAllErr`).

The lowering is the operand and nothing after it: it ends the path with `ldnull; throw` (when the operand did not already), so the path is dead and no value exists. Every position that consumes a value already treats a dead path as one (`isDead` after the operand, the stores, the join labels), as `return` and a call of a `Never` function already did. No change to the builder or to `Tir.Mono` is needed.

The AST lowering gives the same branch the zero value of the type and loses the other branch (#9874: `if ok { 7 } else { f() }` is `0` on the AST path), so the fixture checks the output the program is specified to print rather than comparing the two builds.

## Verification

`scripts/ci/msil-via-tir/never_join.l` (9 of 9 functions from TIR, via the new `check_tir_specified`): `if`/`else` and `match` arms, a `val` initializer, an argument, a condition and a function whose every path never yields; the last call panics with the message of the `Never` function.
