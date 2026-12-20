# D1041: a native coroutine calling `Std.Process.runCapture` calls an async twin, lowered from TIR

Status: accepted (docs/70 phase 4a, #8613; follows D1014).

## Decision

The strict census over the native sweep showed 8 functions that stayed on the AST path because a coroutine called `Std.Process.runCapture` or `runCaptureWithInput`: the AST path redirects the call to the kernel's `hostRunCaptureListAsync` and then projects its `Result[ProcessCaptureResult, String]` into the `Result[ProcessResult, String]` the call was typed as, by hand-built union code that the TIR lowering has no types to repeat.

`Std.Process` now has the projection as ordinary Lyric: `runCaptureAsync` and `runCaptureWithInputAsync` (`@experimental`, same parameters and result as the synchronous functions), which await `hostRunCaptureListAsync` and project with `projectResult`. The dotnet and JVM kernels gain a `hostRunCaptureListAsync` that forwards to the synchronous capture, so the twins have one definition on every target. The native kernel's `hostRunCaptureListAsync` (parks only the calling task) is unchanged.

On `--target native` a call of `runCapture` (3 arguments) or `runCaptureWithInput` (4) inside an `async func` is a call of its twin, through the table that already redirects the socket leaves (`nativeAsyncTwin` in `llvm_codegen.l`, `coroAsyncTwin` in `llvm_tir.l`, `nativeAsyncTwinKey` for the bridge's reachability walk). The two process leaves leave `isCoroLeaf`, so the TIR lowering handles them like `hostRead`.

## Consequences

A coroutine that captures a process lowers from TIR, with the same task-parking behaviour. The AST path's hand-built projection (`emitAsyncRunCapture`) is dead once the AST path is deleted (4a part 18).
