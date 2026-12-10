//! nativeptr.l - `NativePtr[T]` values lowered from TIR on dotnet (docs/70 phase 4c, D1162): a C pointer is a `native int`, the null
//! pointer is zero, and two pointers compare by address; a pointer crosses an erased function value boxed as `IntPtr` (D1315).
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

@unsafe_ffi
func viaClosure(): Bool {
  val f: () -> NativePtr[Byte] = { -> nativeNullPtr() }
  val g: (NativePtr[Byte]) -> NativePtr[Byte] = { p: NativePtr[Byte] -> p }
  g(f()) == nativeNullPtr()
}

func main(): Int {
  println(check())
  println(viaClosure())
  return 0
}
