//! app.l - by-value records at the C boundary lowered from TIR (docs/70 phase 4a, D896): a call of an `extern func`
//! that takes or returns a record, in the form the platform's C ABI passes a struct (two SSE eightbytes, an
//! integer and an SSE one, memory with `sret`), and a closure called back by C with records (the C-ABI
//! trampoline). `native-via-tir-e2e.sh` requires every function from TIR, the same output as the AST path,
//! and a clean AddressSanitizer run.
package App

import Std.Core
import Std.Console as Console

record Vec3 {
  x: Float
  y: Float
  z: Float
}

record DI {
  d: Double
  i: Int
}

record Big {
  a: Double
  b: Double
  c: Double
  d: Double
}

extern func vec3_scale(v: Vec3, k: Float): Vec3 = "vec3_scale"

extern func vec3_sum(v: Vec3): Float = "vec3_sum"

extern func di_make(d: Double, i: Int): DI = "di_make"

extern func di_sum(v: DI): Double = "di_sum"

extern func big_make(s: Double): Big = "big_make"

extern func big_sum(v: Big): Double = "big_sum"

extern func apply_vec(f: (Vec3, Float, NativePtr[Byte]) -> Vec3, ud: NativePtr[Byte]): Vec3 = "apply_vec"

extern func apply_big(f: (Big, NativePtr[Byte]) -> Big, ud: NativePtr[Byte]): Double = "apply_big"

func calls(): Int {
  val v = vec3_scale(Vec3(x = 1.0f32, y = 2.0f32, z = 3.0f32), 2.0f32)
  println(toString(v.x))
  println(toString(v.y))
  println(toString(vec3_sum(v)))
  val di = di_make(1.5, 7)
  println(toString(di.d))
  println(toString(di.i))
  println(toString(di_sum(di)))
  val b = big_make(1.0)
  println(toString(b.d))
  println(toString(big_sum(b)))
  0
}

@unsafe_ffi
func callbacks(): Int {
  val scale: (Vec3, Float) -> Vec3 = { v: Vec3, k: Float -> Vec3(x = v.x * k, y = v.y * k, z = v.z * k) }
  val r = apply_vec(scale, scale)
  println(toString(r.z))
  val twice: (Big) -> Big = { b: Big -> Big(a = b.a * 2.0, b = b.b * 2.0, c = b.c * 2.0, d = b.d * 2.0) }
  println(toString(apply_big(twice, twice)))
  0
}

@unsafe_ffi
func main(): Int {
  val _a = calls()
  val _b = callbacks()
  0
}
