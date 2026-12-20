# D1131: the JVM TIR lowering lowers C bindings, native pointers and callback handles

Status: accepted (docs/70 phase 4b).

The C interface of `Std.Ffi` and `extern func ... = "abs"` (D158, D161, D229) stays on the AST path no longer:

- A `NativePtr[T]` is a `long` address in descriptors (D158), `nativeNullPtr()` is `0`, and `p == q` on two pointers compares the addresses with `lcmp` (the host equality helper takes objects).
- `nativeLoadByte(p, offset)` and `nativeStoreByte(p, offset, v)` read and write the byte at `p + offset` through a one-byte `MemorySegment` (`ofAddress`, `reinterpret(1)`, `get`/`set` with `ValueLayout.JAVA_BYTE`); the pointer, offset and value wait in locals so a branch in one never leaves the others on the stack.
- `nativeKeepCallback(f)` and `nativeReleaseCallback(h)` call `Lyric$Callbacks.keep` and `release`.
- A call of a C function bound with `extern func` is linked by name: the TIR has no declaration for it (the code generator emits its wrapper from the binding), so a function of the unit that the TIR does not declare is looked up in the code generator's registry by name and arity.

Covered by `scripts/ci/jvm-via-tir/cbinding.l`, `extern_cbinding_self_test.l` and `scripts/ci/extern-callback-e2e.sh jvm` under the TIR switch.
