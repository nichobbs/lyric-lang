# Native: try/catch is refused from the TIR lowering (D915)

A function containing `try`/`catch` is refused by the TIR lowering with `error[N0007] <line>:<col>: try/catch is not supported for --target native (D-N-003: no unwinding), in function '<f>' of package '<P>'`, the text the AST lowering gave it (pinned by `llvm_project_self_test.l`). `throw` is wired the same way but the TIR builder does not produce it yet (#9606); `N0024` waits for a span on a by-reference place (#9605).
