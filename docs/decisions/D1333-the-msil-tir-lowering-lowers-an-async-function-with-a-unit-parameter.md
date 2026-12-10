# D1333: the MSIL TIR lowering lowers an async function with a `Unit` parameter (docs/70 phase 4c part 17)

**Status:** accepted; implemented. Extends D1284 (`Unit` parameters of a plain function).

## Problem

`async func tick(u: in Unit, n: in Int): Int` was a TIR fallback ("a Unit parameter"), and the AST lowering of the same function emits invalid IL: the state machine's `object` field for the parameter is read as a value, so the program faults with an `InvalidProgramException`.

## Decision

The state machine's field of a `Unit` parameter (an `object`, D271) has no local: the async lowering skips the parameter's local, its load in `MoveNext` and its reload slot, as a plain function does. A `Unit` parameter whose AST type is neither `object` nor `void` stays a fallback.

## Verification

`scripts/ci/msil-via-tir/async_unit.l`: the AST build faults with an `InvalidProgramException`, the via-TIR build lowers the state machine and prints 5; the function that calls it with a `Unit` argument stays on the AST path (a result-type check in the call lowering that does not recognise the callee), a follow-up.
