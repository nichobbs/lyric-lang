# D1294: a `for` loop over an async generator lowers from the typed IR in a plain function (docs/70 phase 4c part 15)

**Status:** accepted; implemented. The largest group of the census over the compiler's self-tests (`a for loop over Int`, `String`, `Long`, an `Option`, a record: 67 functions, every `for x in gen()` in a `test` block or `main`).

## Decision

The typed IR types the call `gen()` of an async generator as the element, so `for x in gen()` looked like a loop over an `Int`. The AST lowering registers a generator as returning `MIAsyncEnumerable`, which is how `Msil.TirLower.generatorLoop` recognises the call (the callee's registered result). `lowerForGenerator` then follows `emitCollectionForMsil`'s protocol: the call leaves the generator object, `GetAsyncEnumerator(default(CancellationToken))` on it as `IAsyncEnumerable<object>`, and each step blocks on `MoveNextAsync().get_Result()` and reads `get_Current()`, unboxed to the loop variable's type. The loop is the protected region `for` over a host enumerable already used (D1146): `lowerEnumLoop` is that region, parameterised by what a step, the current element and the disposal are, so both loops share it. The disposal is `DisposeAsync()` waited to completion through `AsTask()` and the task's awaiter, so a generator suspended inside a `try` runs its pending `finally` blocks when the loop is left by `break`, `return` or an exception (#7729, #7754, #7767), and an exception the disposal throws while another is in flight is swallowed (ECMA-334 section 13.9.5).

The tokens (the `IAsyncEnumerable<object>` and `IAsyncEnumerator<object>` TypeSpecs, `GetAsyncEnumerator`, `MoveNextAsync`, `get_Current`, `ValueTask<bool>.get_Result`, `DisposeAsync`, `AsTask`) are interned by the code generator when the first such loop needs them (`tirGenLoopEnvMsil`, one closure behind a function for the stage-0 seed, #9682), with the keys the AST lowering uses, so the rows are shared.

A loop over a generator inside an `async` function, or with operands on the evaluation stack, stays on the AST path: its enumerator would have to live across awaits, which the state machine's field count (predicted from the AST lowering) does not allow for yet.

## Verification

`scripts/ci/msil-via-tir/generators.l` is now 10 of 10 functions from TIR (it was nine, `main`'s `for` loops falling back), with the identical output: early `break` runs the generator's `finally` and `defer`, an awaiting generator, a record-free element of `Int` and `String`.
