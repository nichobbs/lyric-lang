# MSIL on TIR: an async function with a `Unit` parameter (docs/70 phase 4c part 17, D1333)

A `Unit` parameter of an `async` function has no local in the state machine's `MoveNext`, so the function lowers from TIR where the AST lowering emits invalid IL. Pinned by `scripts/ci/msil-via-tir/async_unit.l`.
