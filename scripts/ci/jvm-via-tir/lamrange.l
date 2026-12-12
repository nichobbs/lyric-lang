//! lamrange.l - the inferred result of a lambda over a range-typed parameter is not range-checked (docs/70 phase 3c part 14, D1285): the
//! checker gives `{ k: Int range 0 ..= 3 -> k * 2 }` the range type of `k` as its result, and `f(two())` yields 4, outside the range, as on the
//! AST path (which checks bindings, arguments and returns of declared functions, not what a lambda yields).  `jvm-via-tir-e2e.sh` runs it both ways.
package Fixtures.LamRangeViaTir

import Std.Core
import Std.Console as Console

func two(): Int range 0 ..= 3 {
  2
}

func main(): Unit {
  val f = { k: Int range 0 ..= 3 -> k * 2 }
  Console.println(toString(f(two()) == 4))
}
