//! rangearith.l - arithmetic on a range-typed operand is arithmetic on the underlying type (D1281): `c + 1` is an `Int`, and it is
//! checked into the range where it is assigned, so the fourth increment of a variable in `0 ..= 3` panics with `RangeViolated`,
//! while a sum bound to an unrefined `val` or a negation is not checked.
package RangeArithViaTir

import Std.Core
import Std.Console as Console

func countTo(n: in Int): Int {
  var c: Int range 0 ..= 3 = 0
  var i = 0
  while i < n {
    c = c + 1
    i = i + 1
  }
  c
}

func widen(n: in Int): Int {
  val c: Int range 0 ..= 3 = 1
  val d = c + n
  d
}

func negate(): Int {
  val c: Int range 0 ..= 3 = 2
  val d = -c
  d
}

func setTo(n: in Int): Int {
  var c: Int range 0 ..= 3 = 0
  c = n
  c
}

func main(): Unit {
  Console.println(toString(countTo(3)))
  Console.println(toString(widen(10)))
  Console.println(toString(negate()))
  Console.println(toString(setTo(2)))
  Console.println(toString(countTo(4)))
}
