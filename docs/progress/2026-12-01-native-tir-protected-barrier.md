# Native: a protected member's `when:` barrier and a protected type's impl members lower from TIR (docs/70 phase 4a)

## What shipped

- A protected entry or func with a `when:` guard, and every member of a protected type that has one, lower from TIR instead of staying on the AST path. `TFnDecl.barrier` becomes `while not (barrier) { lyric_mutex_wait(<receiver's lock>) }` at the member's entry (`emitBarrierWait`), and each exit of a member of such a type (every `return`, and the fall-off) calls `lyric_mutex_notify_all` on the same lock (`runScopeDefers` for the function scope, so it runs after the member's own `defer` blocks as the AST elaboration's `defer { notify }` does). The code generator names the notifying members (`TirUnitMaps.notifyFns`, from `typeHasBarrierMember`).
- A member of an `impl I for P` block on a protected type `P` (lowered as `P.name.__inner`, the AST wrapper takes the lock) lowers from TIR as well: the declaration finder matched only the type's own entries and funcs. That removes the `Box.fill.__inner` fallback of `llvm_inout_self_test.l`.
