# D1439 - MSIL lowers a `for` over an async generator or a host collection in an async function, an erased `object` parameter of an async function, and a record passed as an extern interface from the typed IR (docs/70 phase 4c part 25)

**Status:** accepted; implemented (#10044: the `for` loop refusals of `async_for_loop_suspend`; #10046: a value passed as `System.IDisposable` or `IEnumerable`).

## Decision

- **A `for` over an async generator or a host collection, in an `async func`.** The loop is a protected region (`lowerEnumLoop`), and the region machinery of D1088 already serves a body that suspends. The enumerator and the unwinding flag are locals read after a suspension, so the state machine saves them in fields like any other local (`syncPromoted`); Pass 1's reservation for a collection loop (`forCollectionAwaitFieldsUpperBoundMsil`) covers them. What was missing is the `finally` guard of `lowerFinallyHandler`: a loop whose body suspends is left by the suspending `leave`, which would run the dispose handler and end the enumeration at the first `await`. The handler now runs only while the state is negative (the loop ended or unwinds). A loop with operands pending on the evaluation stack is still refused.
- **An `object` parameter of an async function.** A reference the AST lowering registers as `object` (a `List` of tuples, a closed generic class) is narrowed when the parameter is read from its `__p` field, as a plain function's parameter is, and the narrowed local is saved in a field of its own type. Async generators keep refusing such a parameter.
- **A record or union of the program passed to a host parameter of an extern interface it implements** (`IDisposable`, `IEnumerable`): the class has the `InterfaceImpl` row, so the reference needs no instruction.

## Verification

`scripts/ci/msil-via-tir/async_for_enumerators.l` (7 of 7 from TIR; a generator loop and a `Set` loop whose bodies suspend, and a `break` out of a guarded generator that disposes it once). Under `LYRIC_MSIL_TIR_STRICT=1`, `async_for_loop_suspend_self_test.l` builds and passes.
