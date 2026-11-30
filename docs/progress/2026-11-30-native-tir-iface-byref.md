# Interface methods with `out`/`inout` parameters are lowered from TIR (docs/70 phase 4a)

## What shipped

- `lowerIfaceCall` (`llvm_tir.l`) dispatches an interface method with an `out` or `inout` parameter other than a bare `Self`. Each such argument passes its place through `byRefArgCopy`, as a direct call does, a reference passed `in` beside one is held for the call (the receiver's box included), and the copy-outs are written back after it. `TirIfaceMethod` gained `byRef`, set from the layout's `methodParamByRef`.
- `tirIfaceLayout` (`llvm_codegen.l`) now marks a method not plain only when `Self` appears in a parameter or the result, or when an `async` method takes a parameter by reference (a suspended coroutine cannot hold a pointer into the caller's frame; that case still falls back and is rejected there as before).
- `llvm_inout_self_test.l` ("out/inout String and record parameters through an interface") builds under `LYRIC_TIR_FALLBACK_STRICT=1` with all 19 cases passing, so the call is lowered from TIR rather than the AST path.

## Still on the AST path

An interface method with a `Self` result (rebox), a `Self` parameter (unbox) or an `out`/`inout Self` parameter (cells), and the by-value implementers' generic slots (N0007); each reports `fallback: the interface method ...` in strict mode.
