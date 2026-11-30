# The native fixed-array suite builds through the bridge pipeline (docs/70 phase 4a, suite migration)

## What shipped

- `llvm_fixed_array_self_test.l` no longer calls `codegenNativePackage`, `codegenNativeBundle` or `unitOfFile`. Run cases go through `compileToNativeWithFlags`; IR cases read the `.ll` the whole pipeline writes (`fullPipelineLl`), so the assertions now describe the TIR lowering's output. All 13 cases pass.
- The IR cases wrote `a[__lyric_unchecked(N)]`, an internal marker that exists only after the shared array lowering and that the checker rejects in source. They use literal indices instead, which the same lowering proves in range; every IR assertion (inline `[N x T]`, no allocation, no ARC calls, no bounds-check panic on a settled access) holds unchanged, so no golden changed.
- The unused `lowerBundleToLl` and `runLl` helpers were deleted.
- The N0010 case (an `extern func` taking an inline array) keeps calling `nativeByValueExternDiagnostics` on a `unitOfFile` unit with its code and message assertions unchanged. That analysis reads `CodegenUnit`s, which the bridge builds the same way; it is not the AST function lowering, so it stays when that is deleted. Only the lowering entry points (`codegenNativePackage`, `codegenNativeBundle`) are migrated off.
