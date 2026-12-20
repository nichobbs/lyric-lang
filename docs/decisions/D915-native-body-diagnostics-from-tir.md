# D915: the native TIR lowering raises the `try`/`catch` and `throw` diagnostics itself

Status: accepted (docs/70 §13 phase 4a, the deletion plan's step 4 groundwork; continues D911).

## Decision

1. **`try`/`catch` and `throw` are hard N0007 from the TIR lowering.** `lowerStmtInner` refuses `TsTry` and `TsThrow` with the AST lowering's text, including its `, in function '<name>' of package '<package>'` suffix, which `LCtx.where_` carries (from the function's DefPath key; shared with the lambdas nested in it). `llvm_project_self_test.l` pins the `try` case, in a dependency's function.
2. **`throw` is not reachable yet.** The TIR builder has no case for a `throw` statement (I0002, #9606), so the refusal fires only once the builder emits `TsThrow`.
3. **`N0024` waits for a span.** A captured variable passed `out`/`inout` is rejected at the argument (`7:33`, pinned by `llvm_inout_self_test.l`); a TIR `out`/`inout` place has no span, so the position cannot be reproduced (#9605, 3c adds `TPlace.span`).
4. **`N0006`, `N0105` and `N0106` stay where they are.** They are checks over interface and impl declarations (nested `Self`, impls of generic interfaces, impl methods with type parameters of their own), run before and apart from the function lowering; deleting the AST function lowering does not touch them.
