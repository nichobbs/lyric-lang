# D1162: `NativePtr[T]` is a `native int` in the TIR lowering on dotnet (docs/70 phase 4c, part 8, slice 6)

**Status:** accepted; implemented. Extends D158.

## Context

A C pointer (`NativePtr[T]`, docs/01 section 11.6, D158) is a `native int` on .NET whatever it points at, `nativeNullPtr()` is `ldc.i4.0; conv.i` and two pointers compare by address. The TIR lowering gave the type no MSIL type, so every function that took, returned, held or compared one was a fallback (22 functions of the compiler closure, among them the `@library` binding glue of `Std.Ffi`).

## Decision

`msilTyOf` maps the host type `lyric.native.NativePtr`1` to `MNativeInt`, `nativeNullPtr()` lowers as the AST lowering does, and `==` and `!=` over two `MNativeInt` values are `ceq`. A pointer crossing an erased function value (boxed as `System.IntPtr` on the AST path) and the pointer accessors (`nativeAddrOf`, the byte reads and writes) stay counted fallbacks.

## Verification

`scripts/ci/msil-via-tir/nativeptr.l` takes, returns and compares a null pointer; output identical to the AST build, every function lowered from TIR.
