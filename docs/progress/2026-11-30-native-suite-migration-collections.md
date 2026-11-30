# The native collections suite builds through the bridge pipeline (docs/70 phase 4a, suite migration)

## What shipped

- `llvm_collections_self_test.l` no longer parses a snippet and calls `codegenNativePackage`; each case goes through `compileToNativeWithFlags`, the pipeline `lyric build --target native` uses, so it exercises the TIR lowering (`LYRIC_NATIVE_VIA_TIR=1`, as `native-via-tir-census.sh` sets it).
- The pipeline type-checks what the direct entry never did. Three kinds of source error surfaced and were fixed in the programs: a missing `import Std.Collections` (all 32), a mutation through an `in` parameter of a value `record` (now `ref record`), and `dictGetValues(m)` returned as a `List` (now the public `mapValues`).
- This is the pattern for the other suites that call `codegenNativePackage` or `codegenNativeBundle` on a parsed file (listed on #8613); each needs the same pass over its programs.
