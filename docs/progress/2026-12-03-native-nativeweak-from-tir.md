# Native: `NativeWeak[T]` lowers from TIR (D1042)

Docs/70 phase 4a (#8613). `NativeWeak[T]` locals, parameters, returns, `NativeWeak(x)` and `upgrade()` lower from TIR through the weak marker type the code generator registers per target, with weak-count retain and release. The 12 `NativeWeak` census entries of `llvm_heap_self_test.l` and `llvm_project_self_test.l` no longer stay on the AST path.
