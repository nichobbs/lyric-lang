//! bitwise.l - the bitwise methods of `Int` and `Long` and the wrapping `toByte` lowered from TIR on dotnet (docs/70 phase 4c,
//! D980); `msil-via-tir-e2e.sh` runs it both ways.
package BitwiseViaTirMsil

import Std.Core

func mask(n: in Int): Int {
  n.and(255).or(256).xor(3)
}

func shifts(n: in Int): Int {
  n.shl(4).shr(2)
}

func longBits(n: in Long): Long {
  n.shl(33).or(7).and(0xFFFFFFFFF)
}

func wrapped(n: in Int): Int {
  n.toByte().toInt()
}

func wrappedLong(n: in Long): Int {
  n.toByte().toInt()
}

func main(): Unit {
  println(mask(300))
  println(shifts(5))
  println(shifts(0 - 64))
  println(longBits(5))
  println(wrapped(300))
  println(wrapped(0 - 1))
  println(wrappedLong(513))
}
