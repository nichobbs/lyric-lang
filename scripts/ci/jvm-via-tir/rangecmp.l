//! rangecmp.l - comparisons and arithmetic on operands of an inline integer range type, from TIR on the JVM (docs/70 phase 4b part 15,
//! D1305): the operand is the underlying integer and the range is checked where a value is assigned to a range-typed place (D1281).
package Fixtures.RangeCmpViaTir

import Std.Core
import Std.Console as Console

func isZero(): Bool {
  var c: Int range 0 ..= 3 = 0
  c == 0
}

func above(c: in Int range 0 ..= 3): Bool {
  c > 1
}

func sum(a: in Int range 0 ..= 3, b: in Int range 0 ..= 3): Int {
  a + b
}

func bump(c: in Int range 0 ..= 3): Int {
  var d: Int range 0 ..= 3 = c
  d = d + 1
  d
}

func two(): Int range 0 ..= 3 {
  2
}

func throughLambda(): Bool {
  val f = { k: Int range 0 ..= 3 -> k * 2 }
  f(two()) == 4
}

func main(): Unit {
  Console.println(toString(isZero()))
  Console.println(toString(above(2)))
  Console.println(toString(above(1)))
  Console.println(toString(sum(3, 3)))
  Console.println(toString(bump(2)))
  Console.println(toString(throughLambda()))
}
