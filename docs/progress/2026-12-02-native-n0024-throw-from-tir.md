# Native: N0024 and throw are refused from the TIR lowering (D921)

A captured variable passed `out`/`inout` inside a closure is refused with N0024 at the argument's position, from the TIR lowering (`TPlace.span`, #9605); a function containing `throw` is refused with N0007 from it as well (the builder emits `TsThrow`, #9606). The messages are the ones the AST lowering gave; tests in `llvm_inout_self_test.l` and `llvm_project_self_test.l`.
