//! nativeptr.l - `NativePtr[T]` values lowered from TIR on dotnet (docs/70 phase 4c, D1152): a C pointer is a `native int`, the null
//! pointer is zero, and two pointers compare by address.
package NativePtrViaTirMsil

import Std.Core

@unsafe_ffi
func nullPtr(): NativePtr[Byte] {
  nativeNullPtr()
}

@unsafe_ffi
func passThrough(p: in NativePtr[Byte]): NativePtr[Byte] {
  p
}

@unsafe_ffi
func isNull(p: in NativePtr[Byte]): Bool {
  p == nativeNullPtr()
}

@unsafe_ffi
func check(): Bool {
  isNull(passThrough(nullPtr()))
}

func main(): Int {
  println(check())
  return 0
}
