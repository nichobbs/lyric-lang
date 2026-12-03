# Native: the TIR lowering raises hard diagnostics itself (docs/70 phase 4a, D911)

## What shipped

- `refuse(c, code, span, why)` and `TirFallback.hard` (`llvm_tir.l`): a construct the AST path rejects with a diagnostic is reported by the TIR lowering instead of falling back; `llvm_codegen.l` raises it at each of its consumers.
- Converted: a generic-slot call taking or returning the receiver's own interface (N0007, #9551: the text now names "a bare Self or a parameter of the interface type"), an `async` interface method with an `out`/`inout` `Self` parameter and a non-place `out`/`inout Self` argument (N0023).
- `llvm_self_test_n3.l`: the #9551 case asserts the new text ("bare Self").
- A generic method on an instance of a generic interface stays an N0007 raised while the vtable is laid out (`llvm_codegen.l`), before any function lowers, so the call lowering never sees it.
- Still open: #9551's lowering itself (the layout must record the `Self` shape of a generic method), and the other AST diagnostics (D911 "Not done").
- A protected type upcast to an interface lowers from TIR: the TIR vtable map (`tirUnitMaps`) keyed only the records the TIR layouts list, so a protected implementer's vtable (laid out by the code generator like a record's) was never found. `llvm_inout_self_test.l` (20/20, strict) no longer reports the upcast fallback. What it still reports is `Box.fill.__inner`: a protected member of a type with a `when:` barrier keeps the AST path (its exit must wake the waiting entries, which TIR does not carry yet).
