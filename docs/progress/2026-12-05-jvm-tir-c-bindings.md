# JVM TIR lowers C bindings, native pointers and callback handles (D1131)

docs/70 phase 4b part 9, #8613. `extern func` C bindings, `NativePtr[T]` values and their equality, `nativeNullPtr`, `nativeLoadByte`, `nativeStoreByte`, `nativeKeepCallback` and `nativeReleaseCallback` lower from TIR on the JVM. `extern_cbinding_self_test.l` passes with the TIR switch on; `scripts/ci/jvm-via-tir/cbinding.l` covers a binding.
