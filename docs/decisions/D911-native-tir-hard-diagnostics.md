# D911: the native TIR lowering raises the diagnostics the AST path raised, instead of falling back

Status: accepted (docs/70 §13 phase 4a, the deletion plan's step 1).

## Decision

1. **A refusal is not a fallback.** `unsupported(c, ...)` in `Lyric.LlvmTir` records a problem and the function stays on the AST path. That is wrong for a construct the AST path rejects with a diagnostic of its own: the fallback only moves the error to a path that is about to be deleted. `refuse(c, code, span, why)` records a *hard* diagnostic (`error[<code>] line:col: why`); `TirFallback.hard` carries it out of `lowerTirFunction`, and every consumer in `llvm_codegen.l` (`tirTry`, the generic-slot instances, TIR-only instances) raises it with `panic`, the shape the emitter turns into a structured diagnostic.
2. **Only a refusal the AST lowering also makes belongs in `refuse`.** A construct the AST path might still lower stays `unsupported`, so the change cannot turn a working program into an error.
3. **First conversions** (all in the interface call lowering): a generic method on an instance of a generic interface (N0007), a generic-slot call that takes or returns the receiver's own interface (N0007, #9551), an `async` interface method with an `out`/`inout` `Self` parameter (N0023) and an `out`/`inout` `Self` argument that is not a place of the interface type (N0023). `selfByRefThroughIfaceMessage` moves to `Lyric.LlvmTir` so both lowerings word N0023 alike; `TirIfaceLayout` carries the interface's qualified name and `TirIfaceMethod` its parameter names for the text.

## Not done

The other AST-lowering diagnostics (`unsupportedAt`'s N0007 family: `try`/`catch`, and the N0024 and N0105/N0106 checks) are raised before or beside the function lowering and move as the AST function lowering is deleted.
