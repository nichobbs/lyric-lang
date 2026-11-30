# The native FFI suite builds through the bridge pipeline (docs/70 phase 4a, suite migration)

## What shipped

- `llvm_ffi_self_test.l` compiles each program with `compileToNativeWithFlags` instead of calling `codegenNativePackage` on a parsed snippet, so it runs through the TIR lowering when `LYRIC_NATIVE_VIA_TIR=1` (as `native-via-tir-census.sh` sets it). All 6 cases pass; the programs needed no source changes.
- Pattern as in the collections suite; the remaining suites are listed on #8613.
