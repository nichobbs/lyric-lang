# D956 - The await hoist enters out/inout places and leaves quantifiers alone

**Status:** accepted, implemented in `Lyric.Tir.AwaitHoist` (docs/70 phase 3c; #9374, follow-up to D504)

## Decision

D504's pass left three shapes it did not enter. Each is now settled:

1. **`out`/`inout` argument places.** A place with an `await` in its receiver or index (`bump(a[await idx()])`) had its `await` evaluate with the call's earlier operands (and the element address) on the stack. The call's operand spine now lists a place's receiver and index in argument order, so an awaiting place operand is bound to a local ahead of the call, like a value argument, and the operands of an `inout` place ahead of an awaiting argument are bound in order. A local or global place has no operands. The binding of an element's receiver is an alias of the place, not a copy (the pass binds with no `XArrayCopy`, which in TIR shares storage): a backend port must keep that.
2. **`old(..)` operands.** Reachable (`old(x + await idx())` with a `@pure async` callee), and already correct: the contracts pass moves each `old` operand into a snapshot local at the function's entry, a plain initializer the pass hoists. Pinned by a test that runs contracts then hoist.
3. **Quantifiers.** A `forall`/`exists` ranges over a type and is never evaluated as code (docs/01, W0002), so `hasAwait` skips its `where` and body as it skips a lambda or `spawn`; the await is not hoisted and not counted.

The note that no backend consumes the pass yet stands; it is carried by phases 4b and 4c.

The contracts pass clones a quantifier with its binders' ids unchanged, which the verifier reports before hoisting; filed separately (#9567), not part of this change.

## Tests

`tir_await_hoist_self_test.l`: an await in an `inout` argument's index is bound ahead of the call (one await in a place before, none after, the package verifies); an `inout` place ahead of an awaiting argument verifies; an await in an `old(..)` operand verifies after contracts and hoist with no stacked await; an await inside a quantifier is not stacked.
