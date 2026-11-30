# The native inline-union suite builds through the bridge pipeline (docs/70 phase 4a, suite migration)

## What shipped

- `llvm_inline_union_self_test.l` no longer calls `codegenNativePackage` or `codegenNativeBundle`. Run cases use `compileToNativeWithFlags`; IR cases read the `.ll` the whole pipeline keeps (the build is given a clang argument that cannot succeed, so the IR survives); the two multi-package cases go through `compileProjectToNativeWithFlags` over `NativeSourcePackage`s; the wasm32 layout case passes its triple to the same entry. All 23 cases pass and no IR assertion changed.
- The bridge type-checks what the direct entry never did, so three programs were corrected: bare `V` was ambiguous between two unions in the NaN case (now `Inl.V`), the cross-package library's declarations are `pub` and imported, and the same-named-enum case needs no import.
- The `List`/`Map` case used `xs.toList()`, which the TIR builder rejects (#9541, I0002 on every target); it uses `xs.toArray()` until that is fixed, and the `toList` copy must come back to this case when #9541 lands.
- The two N0010 cases keep calling `nativeByValueExternDiagnostics` on `unitOfFile` units, unchanged (the analysis reads `CodegenUnit`s, not the AST function lowering).
