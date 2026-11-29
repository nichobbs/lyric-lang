# The native TIR lowering takes `buffer[T]` (docs/70 phase 4a, D899)

## What shipped

- `buffer[T]` types, element reads and writes with the bounds check and copy on write, `buffer.length`, `for x in b`, `withPointer` and `withMutPointer` in `llvm_tir.l`; the code generator registers the block type and its element size per element type.
- `nativeLoadByte` and `nativeStoreByte` lower from TIR; a lambda that only reads a captured `var` is a by-value capture (the lowering keeps the fallback for one that writes it).
- `Std.Parallel` (`parallel_tests.l`) lowers entirely from TIR (it had eight fallbacks on `#-2[...]` types); `llvm_buffer_self_test.l` passes with TIR on.
- `scripts/ci/native-via-tir/buffers.l` and its e2e section pin the TIR output against the AST path's and run it under AddressSanitizer.
