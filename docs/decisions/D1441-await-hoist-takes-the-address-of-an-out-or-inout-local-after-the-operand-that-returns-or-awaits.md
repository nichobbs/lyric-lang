# D1441 - the await-hoist pass evaluates an operand that returns or awaits before the address of an `out` or `inout` local ahead of it (docs/70 phase 4c part 25)

**Status:** accepted; implemented (#10044, the "a return while operands are on the evaluation stack" and "an await while operands are on the evaluation stack" refusals of `inout_receiver`, `named_arg_eval_order`).

## Decision

`Lyric.Tir.AwaitHoist` leaves a call's first operand where it is when it awaits or returns (`?`), because the first operand evaluates on an empty stack. A call whose first argument is an `out` or `inout` local (or global) breaks that: the local has no operand of its own, so the backend pushes its address first, and `setTo(x, f()?)` returned with a managed pointer on the stack. `Spine.addressAhead` marks such a call (the first by-reference argument before any operand, and no operand of a place of it), and the first operand is then bound to a temporary like any later one: it is evaluated first, then the address is taken. The address of a local has no effect, so the order of effects is the source's.

The pass also leaves a literal operand in place instead of binding it (a literal, or one widened to its parameter's type, has no effect and no value to protect), as the AST pass does: the typed IR's hoisted temporaries then match the state-machine fields Pass 1 predicted from the AST's shape (`named_arg_eval_order`'s `operandsBeforeAwait`, which needed one field more).

The pass is shared, so the JVM and native lowerings receive the same shape, which is harmless there.

## Verification

`scripts/ci/msil-via-tir/byref_before_exit.l` (11 of 11 from TIR: `inout` and `out` ahead of a `?` that succeeds and one that returns, and ahead of an `await`).
