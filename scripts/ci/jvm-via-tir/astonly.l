//! astonly.l - the functions the checker synthesises after the TIR is built (docs/70 phase 4b, D1006, D1034): the structural
//! `toString` renderers (`__lyric_str_N`) are typed functions in the TIR, so `main`, which calls them, lowers from TIR too; the
//! census must not count a renderer as a function with no TIR body.  `jvm-via-tir-e2e.sh` runs it both ways.
package AstOnlyViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

record P {
  x: Int
  y: Int
}

func main(): Unit {
  val p = P(x = 1, y = 2)
  val xs: List[Int] = newList()
  xs.add(7)
  Console.println(toString(p))
  Console.println(toString(xs))
}
