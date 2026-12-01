# Native: a protected member's `when:` barrier lowers from TIR (docs/70 phase 4a)

## What shipped

- A protected entry or func with a `when:` guard, and every member of a protected type that has one, lower from TIR instead of staying on the AST path. `TFnDecl.barrier` becomes `while not (barrier) { lyric_mutex_wait(<receiver's lock>) }` at the member's entry (`emitBarrierWait`), and each exit of a member of such a type (every `return`, and the fall-off) calls `lyric_mutex_notify_all` on the same lock (`runScopeDefers` for the function scope, so it runs after the member's own `defer` blocks as the AST elaboration's `defer { notify }` does). The code generator names the notifying members (`TirUnitMaps.notifyFns`, from `typeHasBarrierMember`).
- This removes the last `Box.fill.__inner` fallback of `llvm_inout_self_test.l`.
