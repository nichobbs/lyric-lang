//! hostmisc.l - a `Byte` widened to `Long` and `ULong`, `Byte` wrapping arithmetic, `hashCode`, `Float.toChar`, compound assignment to `Byte`
//! elements, lowered from TIR on the JVM (docs/70 phase 4b, D1130).
package Fixtures.HostMiscViaTir

import Std.Core
import Std.Console as Console
import Std.Collections

func widen(b: in Byte): Long {
  val l: Long = b
  l + 1
}

func widenU(b: in Byte): ULong {
  val u: ULong = b
  u + 1u64
}

func wraps(a: in Byte, b: in Byte): Int {
  a.wrappingAdd(b).toInt() * 1000000 + a.wrappingSub(b).toInt() * 1000 + a.wrappingMul(b).toInt()
}

func hashes(): Int {
  val a = hashCode(7)
  val b = hashCode(7i64)
  val c = hashCode("ab")
  a + b + c
}

func floatChar(f: in Float): Char {
  f.toChar()
}

func byteElems(): Int {
  var xs: array[3, Byte] = [250.toByte(), 3.toByte(), 100.toByte()]
  xs[0] += 3.toByte()
  xs[1] *= 20.toByte()
  xs[2] -= 50.toByte()
  xs[0].toInt() * 1000000 + xs[1].toInt() * 1000 + xs[2].toInt()
}

func byteList(): Int {
  val ys: List[Byte] = newList()
  ys.add(250.toByte())
  ys.add(3.toByte())
  ys[0] += 5.toByte()
  ys[1] *= 50.toByte()
  ys[0].toInt() * 1000 + ys[1].toInt()
}

func main(): Int {
  Console.println(toString(widen(200.toByte())))
  Console.println(toString(widenU(200.toByte())))
  Console.println(toString(wraps(250.toByte(), 10.toByte())))
  Console.println(toString(hashes()))
  Console.println(toString(floatChar(65.0f32)))
  Console.println(toString(byteElems()))
  Console.println(toString(byteList()))
  0
}
