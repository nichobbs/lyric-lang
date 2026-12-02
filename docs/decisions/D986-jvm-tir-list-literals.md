# D986: `List` literals are lowered from TIR on the JVM (docs/70 phase 4b, slice 23)

Status: accepted; shipped. Slice 23 of the plan of D930.

## Decision

`[a, b, c]` typed as a `List[T]` (the host `ArrayList` of D949) is lowered as a fresh `ArrayList` with each element boxed and added, the elements evaluated in order. A literal of any other type (a slice, an array) still falls back, with its type in the reason, until the slice representation is decided (the plan of D930, step 3).

## Verification

`scripts/ci/jvm-via-tir/lists.l` gains a literal (`val xs: List[Int] = [3, 4, 5]`) and lowers 9 of 9 functions with the AST path's output.
