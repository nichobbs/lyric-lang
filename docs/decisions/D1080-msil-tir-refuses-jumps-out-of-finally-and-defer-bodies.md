# D1080: the MSIL TIR lowering refuses a return, break or continue that leaves a finally or defer body (docs/70 phase 4c part 3)

Status: accepted; shipped. Follows the review of D1078 and D1079.

## Decision

CIL leaves a `finally` handler only through `endfinally`: a `leave`, `br` or `ret` out of one is invalid IL. `LCtx.inFinally` counts the `finally` and `defer` bodies around the code being lowered and every `LoopLabels` records the count at the loop's entry. A `return` anywhere inside such a body, and a `break` or `continue` whose loop was entered outside it, make the function a fallback with the reason `a return`/`break`/`continue out of a finally or defer body`, so the function keeps the AST lowering, exactly as before this slice. The checker already rejects `break` and `continue` out of such a body (T0130), so those two arms are a guard against a checker change; a `return` there is accepted by the checker and the AST lowering emits invalid IL for it too (#9704), so the fallback keeps the TIR path from adding a second source of the same bug and does not fix the program. A loop that lies wholly inside the body is unaffected: its jumps stay inside the handler and lower from TIR. Catch handlers are not restricted, as `leave` is valid out of them.

## Verification

`scripts/ci/msil-via-tir/finallyloops.l`: loops with `break` and `continue` wholly inside a `finally` and a `defer` body lower and run identically both ways (3 of 3 lowered).
