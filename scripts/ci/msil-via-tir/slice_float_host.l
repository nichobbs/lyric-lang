package SliceFloatHost

import Std.Core

@unsafe_ffi
@externStatic
@externTarget("System.Runtime.InteropServices.Marshal.AllocHGlobal")
func allocBytes(size: in Int): NativePtr[Byte] = ()

@unsafe_ffi
@externStatic
@externTarget("System.Runtime.InteropServices.Marshal.FreeHGlobal")
func freeBytes(ptr: in NativePtr[Byte]): Unit = ()

@unsafe_ffi
@externStatic
@externTarget("System.Runtime.InteropServices.Marshal.ReadInt32")
func readInt32(ptr: in NativePtr[Byte], ofs: in Int): Int = ()

@unsafe_ffi
@externStatic
@externTarget("System.Runtime.InteropServices.Marshal.Copy")
func copyFloats(source: in slice[Float], startIndex: in Int, dest: in NativePtr[Byte], length: in Int): Unit = ()

@unsafe_ffi
func run(): Int {
  val xs: slice[Float] = [1.5f32, 2.25f32, 0.0f32 - 3.0f32]
  val p = allocBytes(12)
  copyFloats(xs, 0, p, 3)
  println(toString(readInt32(p, 0)))
  println(toString(readInt32(p, 4)))
  println(toString(readInt32(p, 8)))
  freeBytes(p)
  0
}

func main(): Int {
  run()
}
