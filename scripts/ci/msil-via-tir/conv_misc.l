//! conv_misc.l - the conversion methods of `Char` and `Byte` and the bitwise methods of a host enum, lowered from TIR on dotnet (docs/70
//! phase 4c part 17, D1316): `Char.toLong`, `Char.toDouble`, `Char.toByte`, `Byte.toDouble`, `Byte.toFloat`, `Double.toByte` and
//! `Float.toByte` (a floating-point receiver truncates to `Int` first and wraps modulo 256), `a.or(b)` and `a.shl(n)` on `BindingFlags`, and `toString` of a
//! host value type.  `msil-via-tir-e2e.sh` runs it both ways.
package ConvMiscViaTirMsil

import Std.Core

extern type Flags = "System.Reflection.BindingFlags"

extern type Dow = "System.DayOfWeek"

func charLong(c: in Char): Long {
  c.toLong() * 1000000000000
}

func charDouble(c: in Char): Double {
  c.toDouble() + 0.5
}

func charByte(c: in Char): Byte {
  c.toByte()
}

func byteDouble(b: in Byte): Double {
  b.toDouble() / 2.0
}

func byteFloat(b: in Byte): Float {
  b.toFloat() + 1.0
}

func doubleByte(d: in Double): Byte {
  d.toByte()
}

func publicStatic(): Flags {
  Flags.Public.or(Flags.Static)
}

func shifted(): Flags {
  Flags.Public.shl(0)
}

func main(): Int {
  println(toString(charLong('A')))
  println(toString(charDouble('A')))
  println(toString(charByte('A')))
  println(toString(byteDouble(7u8)))
  println(toString(byteFloat(7u8)))
  println(toString(doubleByte(300.9)))
  println(toString(publicStatic() == Flags.Static.or(Flags.Public)))
  println(toString(shifted() == Flags.Public))
  println(toString(Dow.Friday))
  0
}
