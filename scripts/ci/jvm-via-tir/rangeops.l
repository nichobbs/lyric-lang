//! rangeops.l - a compound assignment on a place of an inline range type, lowered from TIR on the JVM (docs/70 phase 4b part 14, D1267): the
//! operator works on the `int` the place is held as, and the result of `x += n` is checked against the range before it is stored.
package Fixtures.RangeOpsViaTir

import Std.Core
import Std.Console as Console

func bump(n: in Int): Int {
  var x: Int range 0 ..= 3 = 1
  x += n
  x
}

func main(): Int {
  Console.println(toString(bump(1)))
  Console.println(toString(bump(2)))
  0
}
