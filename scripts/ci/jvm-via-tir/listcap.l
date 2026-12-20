//! listcap.l - a `List` with a reserved capacity and `clear`, lowered from TIR on the JVM (docs/70 phase 4b, D1052): the
//! `newListWithCapacity` of the collections kernel is `new ArrayList(int)`, `clear` empties the list in place.
package ListCapViaTirJvm

import Std.Core
import Std.Collections
import Std.Console as Console

func reserved(n: in Int): List[Int] {
  val xs: List[Int] = newListWithCapacity(n)
  var i = 0
  while i < n {
    xs.add(i + 1)
    i = i + 1
  }
  xs
}

func cleared(xs: in List[Int]): Int {
  xs.clear()
  xs.count
}

func main(): Unit {
  val xs = reserved(4)
  Console.println(toString(xs.count))
  Console.println(toString(xs[3]))
  Console.println(toString(cleared(xs)))
  Console.println(toString(xs.count))
}
