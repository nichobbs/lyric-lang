//! astonly.l - the functions the checker synthesises after the TIR is built (docs/70 phase 4b, D1006): the
//! structural `toString` renderers (`__lyric_str_N`) have no TIR body by design, so they are not fallbacks, and
//! `main`, which calls them, stays on the AST path for the structured `toString` (a lowering gap, not a missing
//! body) and is the one counted fallback, which `LYRIC_JVM_VIA_TIR_TRACE=1` names.  `jvm-via-tir-e2e.sh` runs it both ways.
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
