# D1334: a call of an async function in a plain function blocks on its task in the MSIL TIR lowering (docs/70 phase 4c part 17)

**Status:** accepted; implemented. Extends D1090 (`await` outside a state machine) and closes #9939, whose repro was misdiagnosed as a `Unit`-argument problem: any call of an async function from a plain function fell back.

## Problem

The checker gives a call of an async function the awaited type, and the callee's registered result is its `Task`. Inside a state machine the call is awaited in place (`isImplicitAwait`), but in a plain function or an async generator the call was lowered as an ordinary call whose result check ("a call whose result type I is not the callee's Task<I>") failed, so the function stayed on the AST path.

## Decision

Outside a state machine, a direct call whose callee returns a task of the type the checker gave the call is lowered as the blocking await of itself (`isImplicitBlockingAwait`, then `lowerBlockingAwait`: `GetAwaiter().GetResult()`), as the AST lowering does. A `spawn` is unaffected (it lowers its operand through the await-operand path and the handle is a task).

## Verification

`scripts/ci/msil-via-tir/async_plain.l`: 4 of 4 from TIR, output identical to the AST build. `async_unit.l` is a full `check_tir_correct` again (3 of 3: the state machine of D1333 and its plain caller).
