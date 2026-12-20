# D1103: Slice `append`, `concat` and `slice` are lowered from TIR on dotnet as fresh arrays (docs/70 phase 4c, part 4, slice 7)

**Status:** accepted; implemented. Extends D976.

## Decision

`append(x)`, `concat(ys)` and `slice(start, end)` of a slice with a scalar or `String` element make a fresh `T[]` and copy with an index loop, so a slice value is never aliased, as the AST lowering does. Every operand is evaluated into a local before the loop (receiver first, then the arguments, in order), because the loop branches backwards and a backward branch needs an empty evaluation stack: a use of one of these while operands of an enclosing expression are on the stack (`pending`) falls back with that reason. `slice(start, end)` panics unless `0 <= start <= end <= length`, with the AST lowering's message `slice(start, end) requires 0 <= start <= end <= length`. A `concat` of slices of different element types, or of a slice with a `List`-backed one, is not lowered.

## Verification

`scripts/ci/msil-via-tir/slices.l` is now lowered 10 of 10, and `slicebounds.l` (the violated bound) panics with the same message on both builds; both run in `msil-via-tir-e2e.sh`, and ilverify reports no error.
