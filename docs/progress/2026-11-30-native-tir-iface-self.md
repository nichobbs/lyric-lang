# Interface methods with a `Self` parameter or result are lowered from TIR (docs/70 phase 4a)

## What shipped

- A bare `Self` parameter taken by value is passed as the erased `i8*`: `lowerIfaceCall` (`llvm_tir.l`) takes the object pointer out of the argument's interface box (`selfSlotArg`), or the reference itself when the argument is a plain reference.
- A bare `Self` result comes back as the erased `i8*` and is reboxed with the receiver's own vtable into a fresh interface value the caller owns, as the AST path's `reboxErasedSelfResult` does.
- `TirIfaceMethod` gained `selfParams` and `retIsSelf`; `tirIfaceLayout` (`llvm_codegen.l`) marks a method not plain only for an `out`/`inout Self` parameter, or for an `async` method with a by-reference or `Self` parameter or a `Self` result.
- `llvm_inout_self_test.l` has a case with a by-value and a heap implementer under ASan; the suite passes (20 cases) with `LYRIC_TIR_FALLBACK_STRICT=1`, and the same program returns the AST path's value.

## Still on the AST path

An `out`/`inout Self` parameter (the cells), and the by-value implementers' generic slots (N0007).
