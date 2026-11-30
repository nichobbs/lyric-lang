# The native buffer and C ABI suites build through the bridge pipeline (docs/70 phase 4a, suite migration)

## What shipped

- `llvm_buffer_self_test.l` compiles each program with `compileToNativeWithFlags`; its unused multi-package bundle helpers (`lowerBundleToLl`, `runLl`) are removed. 11 of 11 pass with `LYRIC_NATIVE_VIA_TIR=1` under ASan.
- `llvm_c_abi_self_test.l`: runs with a C helper go through the bridge with the C file as a clang input, and the IR-shape cases read the `.ll` the compile writes (`LYRIC_KEEP_LL` is set for that, since a successful host-triple link deletes it). 12 of 12 pass.
- Source errors the bridge's checks exposed in the programs: foreign records need a file-level `@unsafe_ffi`.

## Still on the old path, and why

- The C ABI suite's `nativeByValueExternDiagnostics` cases build code-generator units by hand (`unitOfFile`); that analysis has to be ported before `Lyric.LlvmCodegen`'s AST entry is deleted.
- One C ABI test writes foreign record fields in place; the bridge's checks contradict each other on that (V0015 against the type checker, #9536) and reject an element write of an array field (T0157, #9535). It keeps the old harness, with its original source, until the checker settles those.
