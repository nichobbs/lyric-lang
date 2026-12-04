//! widen.l - widening conversions lowered from TIR on the JVM (docs/70 phase 4b, D1088): a `Byte` to `Int` and `UInt`, and a
//! `UInt` (an `int` holding the unsigned value) zero-extended to `ULong`.
package Fixtures.WidenViaTir

import Std.Core
import Std.Console as Console

val BIG: Byte = 250u8

func bigAsInt(): Int {
  val i: Int = BIG
  i
}

func byteInt(b: in Byte): Int {
  val i: Int = b
  i + 1
}

func byteUInt(b: in Byte): UInt {
  val u: UInt = b
  u
}

func uintWide(u: in UInt): ULong {
  val l: ULong = u
  l
}

func main(): Int {
  Console.println(toString(byteInt(200.toByte())))
  Console.println(toString(byteUInt(200.toByte())))
  Console.println(toString(uintWide(4000000000)))
  Console.println(toString(bigAsInt()))
  0
}
