# Native: `out`/`inout Self` interface parameters lower from TIR (docs/70 phase 4a)

## What shipped

- A call through an interface value whose method takes a parameter as `out` or `inout` of a bare `Self` (#8252) is lowered from TIR. `TirIfaceMethod` gains `selfByRef`; `tirIfaceLayout` (`llvm_codegen.l`) fills it from `methodParamSelfByRef` and no longer marks such a method as not plain (an `async` method with one still falls back). `lowerIfaceCall` (`llvm_tir.l`) passes the erased `i8*` of a stack cell holding the interface value's object (`selfCellArg`) and, after the call, boxes whatever the cell holds with the receiver's vtable, stores the box into the caller's place and releases the box it replaced (`finishSelfCells`). The vtable thunks for by-value implementers are shared with the AST path and unchanged.
- Verified by the three #8252 cases of `llvm_inout_self_test.l` (20/20 pass, ASan) with the TIR lowering on.

## Still on the AST path

- A protected type upcast to an interface (`an upcast of #… to #… (vtables of the record: [])`), seen in the last case of `llvm_inout_self_test.l`, and async interface methods with a by-reference or `Self` parameter.
