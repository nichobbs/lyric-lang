//! natconv.l - conversions to and from `Nat`, and `toString` of a `Unit`, lowered from TIR on the JVM (docs/70 phase 4b part 14, D1269): `.toNat()` is
//! the checked conversion of a non-negative value (`__lyricToNat`), `Nat.toInt` truncates as `Long.toInt` does, `Nat.toLong` is the value, and a
//! `Unit` renders as `()`.
package Fixtures.NatConvViaTir

import Std.Core
import Std.Console as Console

func natToInt(n: in Nat): Int {
  n.toInt()
}

func natToLong(n: in Nat): Long {
  n.toLong()
}

func intToNat(i: in Int): Nat {
  i.toNat()
}

func longToNat(l: in Long): Nat {
  l.toNat()
}

func unitText(): String {
  val u = Console.println("effect")
  toString(u)
}

func main(): Int {
  Console.println(toString(natToInt(intToNat(3))))
  Console.println(toString(natToLong(longToNat(5000000000i64))))
  Console.println(unitText())
  0
}
