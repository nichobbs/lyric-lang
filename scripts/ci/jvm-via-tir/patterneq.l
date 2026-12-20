//! patterneq.l - `val whole @ (a, b) = e` binds the whole value and the names of the sub-pattern, and `==` on a type parameter is
//! value equality through `__lyricKeyEq` (docs/70 phase 4b part 13, D1262).
package PatternEqViaTirJvm

import Std.Core
import Std.Console

func sumPair(t: in (Int, Int)): Int {
  match t {
    case (x, y) -> x + y
  }
}

func same[T](a: in T, b: in T): Bool {
  a == b
}

func main(): Unit {
  val pair = (3, 4)
  val whole @ (a, b) = pair
  println(toString(a * 10 + b))
  println(toString(sumPair(whole)))
  val nested = ((1, 2), 10)
  val (inner @ (p, q), r) = nested
  println(toString(p + q + r + sumPair(inner)))
  println(toString(same(5, 5)))
  println(toString(same("a", "b")))
  println(toString(same((1, 2), (1, 2))))
}
