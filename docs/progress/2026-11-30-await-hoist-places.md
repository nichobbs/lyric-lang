# The await hoist enters out/inout places (docs/70 phase 3c, D956)

## What shipped

- `Lyric.Tir.AwaitHoist` binds an `await` in an `out`/`inout` argument's receiver or index ahead of the call, and the place operands of an `inout` argument that precede an awaiting argument in order (#9374).
- A quantifier's `where` and body are never hoisted or counted (never evaluated as code); an `old(..)` operand is hoisted as the entry snapshot the contracts pass makes of it.
- `tir_await_hoist_self_test.l` pins the four cases.
