# Eight more native suites build through the bridge pipeline (docs/70 phase 4a, suite migration)

## What shipped

- `llvm_self_test_n3`, `llvm_self_test_n34`, `llvm_self_test_impl_direct`, `llvm_self_test_async`, `llvm_codegen_self_test`, `llvm_opaque_self_test`, `bindgen_self_test` and `llvm_self_test_self_iface` no longer call `codegenNativePackage` or `codegenNativeBundle`. Run cases use `compileToNativeWithFlags`; multi-package cases use `compileProjectToNativeWithFlags` over `NativeSourcePackage`s; the bindgen suite passes its C source and `-fsanitize=address` as clang flags. 14, 5, 5, 38, 57, 13, 13 and 9 cases pass. No IR assertion changed.
- A codegen refusal is read from the contained `Emitter.emit` diagnostic, whose message carries the original code (the opaque suite's N0101 and N0104 cases). A checker rejection is read through `checkSourceTypesNative` (the async suite's un-awaited task is now T0043 from the checker, where it was a backend message).
- The bridge type-checks what the direct entry never did, so programs were corrected: the same-package `println` shim is gone (`println` is a reserved built-in), `import Std.Collections` where `List`/`Map` appear, cross-package items are `pub` and imported (the two bare-name-fallback cases now import `A`), and UFCS calls use the dot-named form.
- The N0010 and N0006 cases keep calling their analyses (`nativeByValueExternDiagnostics`, `nativeSelfShapeDiagnostics`) on `unitOfFile` units: those read `CodegenUnit`s, not the AST function lowering.
- Still on the direct entry: the last C ABI case (blocked by #9535 and #9536, both checker-side) and two cases of `llvm_enum_case_resolve_self_test.l` (#9544, a checker bug: a bare case name shared by an enum and a union is typed as the union).
