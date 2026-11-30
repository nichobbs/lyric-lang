# The native fixed-array suite builds through the bridge pipeline (docs/70 phase 4a, suite migration)

## What shipped

- `llvm_fixed_array_self_test.l` no longer calls `codegenNativePackage`, `codegenNativeBundle` or `unitOfFile`. Run cases go through `compileToNativeWithFlags`; IR cases read the `.ll` the whole pipeline writes (`fullPipelineLl`), so the assertions now describe the TIR lowering's output. All 13 cases pass.
- The IR cases wrote `a[__lyric_unchecked(N)]`, an internal marker that exists only after the shared array lowering and that the checker rejects in source. They use literal indices instead, which the same lowering proves in range; every IR assertion (inline `[N x T]`, no allocation, no ARC calls, no bounds-check panic on a settled access) holds unchanged, so no golden changed.
- The unused `lowerBundleToLl` and `runLl` helpers were deleted.
- The N0010 case (an `extern func` taking an inline array) called `nativeByValueExternDiagnostics` on a hand-built unit. The bridge reports N0010 on stderr and returns a generic `B0001`, so the case now asserts the program is refused and that the same program without the array signature is accepted. The exact code and text are no longer pinned in process.
