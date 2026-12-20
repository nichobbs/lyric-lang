//! byteops.l - operators on `Byte` lowered from TIR on dotnet (docs/70 phase 4c, D1143): `+`, `-` and `*` panic when the result leaves 0..255 (the
//! last call, in both builds), `/` and `%` are unsigned, comparisons order the unsigned values.
package ByteOpsViaTirMsil

import Std.Core

func plus(a: in Byte, b: in Byte): Byte {
  a + b
}

func minus(a: in Byte, b: in Byte): Byte {
  a - b
}

func times(a: in Byte, b: in Byte): Byte {
  a * b
}

func quotient(a: in Byte, b: in Byte): Byte {
  a / b
}

func remainder(a: in Byte, b: in Byte): Byte {
  a % b
}

func larger(a: in Byte, b: in Byte): Bool {
  a > b
}

func main(): Int {
  println(plus(100, 100).toInt())
  println(minus(10, 3).toInt())
  println(times(15, 17).toInt())
  println(quotient(250, 7).toInt())
  println(remainder(250, 7).toInt())
  println(larger(200, 100))
  println(larger(5, 250))
  println(plus(200, 100).toInt())
  return 0
}
