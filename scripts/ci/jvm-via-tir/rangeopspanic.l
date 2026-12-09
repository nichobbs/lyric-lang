//! rangeopspanic.l - a compound assignment whose result leaves its inline range type panics with `RangeViolated` (docs/70 phase 4b part 14, D1267).
package Fixtures.RangeOpsPanicViaTir

import Std.Core
import Std.Console as Console

func bump(n: in Int): Int {
  var x: Int range 0 ..= 3 = 1
  x += n
  x
}

func main(): Int {
  Console.println(toString(bump(1)))
  Console.println(toString(bump(5)))
  0
}
