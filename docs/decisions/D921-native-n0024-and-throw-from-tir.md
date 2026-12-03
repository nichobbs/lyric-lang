# D921: N0024 and the `throw` diagnostic are raised from the native TIR lowering

Status: accepted (docs/70 §13 phase 4a, the deletion plan's step 4 groundwork; completes D915's open items).

## Decision

1. **N0024 at the argument.** A by-reference argument whose slot is a closure capture is refused with `error[N0024] <line>:<col>: ...` at `TPlace.span`, the span the builder records for an `out`/`inout` argument (#9605, `Lyric.Tir`). `Slot` carries the source name of a local (`name`) and, for a captured one, the name to report (`capName`); `capturedByRefArgMessage` lives in `Lyric.LlvmTir`, which the AST lowering's check reads too until it is deleted. `llvm_inout_self_test.l` pins `7:33`.
2. **`throw` is live.** The builder now emits `TsThrow` (#9606), so the lowering's refusal of D915 fires: `error[N0007] 3:3: 'throw' is not supported for --target native (D-N-003: panics abort), in function 'fail' of package 'Th.Lib'`, pinned by `llvm_project_self_test.l`.

With this, every diagnostic the AST function lowering raises for a function body (`try`/`catch`, `throw`, N0024) is raised from TIR too.
