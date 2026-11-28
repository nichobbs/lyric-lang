# native: the TIR lowering takes a call of an async interface method (D893)

docs/70 phase 4a part 10. An `async` method called through an interface value awaits the task its vtable slot returns, from TIR (`lowerIfaceCall`, `TirIfaceMethod.asyncElem`). The census loses the `the interface method get` fallbacks; interface methods with a `Self` result or parameter or a by-reference parameter stay on the AST path. Covered by `llvm_stdlib_self_test.l`.
