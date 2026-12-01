//! collfallbacks.l - the collection operations the TIR lowering leaves to the AST lowering (docs/70 phase 4b, D949, D950):
//! a compound assignment to a list element and `indexOf`.  `jvm-via-tir-e2e.sh` builds it both ways and requires the same
//! output and a counted fallback with its reason for each, next to a function that does lower.
package CollFallbacksViaTirJvm

import Std.Core
import Std.Collections
import Std.Console as Console

func bump(xs: in List[Int]): Int {
  xs[1] += 5
  xs[1]
}

func position(xs: in List[Int], v: in Int): Int {
  xs.indexOf(v)
}

func total(xs: in List[Int]): Int {
  var t = 0
  for x in xs {
    t = t + x
  }
  t
}

func main(): Unit {
  val xs: List[Int] = newList()
  xs.add(4)
  xs.add(6)
  xs.add(8)
  Console.println(toString(bump(xs)))
  Console.println(toString(position(xs, 8)))
  Console.println(toString(position(xs, 99)))
  Console.println(toString(total(xs)))
}
