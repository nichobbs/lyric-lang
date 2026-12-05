# D1088: the MSIL TIR lowering lowers `try` and `defer` in async functions, resuming into a protected region through its own dispatch (docs/70 phase 4c part 5)

Status: accepted; shipped.

## Context

D1087 left every `try` and `defer` in an `async func` on the AST path. V0012 already forbids an `await` written inside a `try`, `catch` or `finally` of an async function, but an `await` after a `defer` sits inside the region the `defer` opens (`defer D; rest` is `try { rest } finally { D }`), as does one in a `for` loop's disposal region. The CLR allows a branch into a protected region only at its first instruction, so resuming a state machine at such an await needs the lowering of #7754.

## Decision

1. **Region dispatch.** `Msil.TirLower.closeRegion` ports `genRegionDispatchMsil`. A region records the index of the next suspension when it opens; when it closes and holds suspensions `[mark, count)`, the region's first instruction becomes `switch (state - mark)` to each suspension's target (a nested region's entry for a suspension in a nested region), and the targets the top-level state switch uses are redirected to the region's entry (`AwState.dispatch`, `TirAsyncBody.dispatchLabels`, consumed by `synthesizeAsyncSmPhaseBMsil`). A running state machine has a negative state, which `state - mark` turns into a huge unsigned value that falls through the switch.
2. **`finally` runs once.** A `finally` (or `defer`) handler of a region that suspends starts with `state < 0 ? run : skip`: the suspending `leave` passes through it with the state at the await's index, and only the completion or unwind path runs it, as `genFinallyGuardBeginMsil` does.
3. **Handlers cannot suspend.** A suspension inside a catch or finally body is refused (`an await in a catch or finally body`, as V0012 does for the source form).
4. **Epilogue in async.** A `return` inside a protected region stashes its value and `leave`s to the function epilogue, which an async body now also emits (its `ret` is patched to complete the state machine).
5. **Pre-scan.** `collectAwaitTypesStmtPB` counts the awaits inside a `defer` block, so Pass 1's field prediction covers the TIR body's awaiter fields.

## Verification

`scripts/ci/msil-via-tir/asyncs_region.l`: `try` without an await in the body, `finally`, a `defer` followed by awaits (once and twice), an early `return` after the awaits, a `defer` in a loop with `break`; identical to the AST build, ilverify-clean.
