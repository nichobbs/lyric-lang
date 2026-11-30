//! listtolist.l - `List[T].toList()` is a shallow copy, lowered from TIR (docs/70 phase 3c, D918).
//! `native-via-tir-e2e.sh` runs it both ways and under AddressSanitizer.
package ListToListViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

func main(): Int {
  val xs: List[Int] = newList()
  xs.add(1)
  xs.add(2)
  val copy = xs.toList()
  xs.add(3)
  copy.add(9)
  Console.println(toString(xs.count))
  Console.println(toString(copy.count))
  Console.println(toString(copy[1]))
  val names: List[String] = newList()
  names.add("a")
  val dup: List[String] = names.toList()
  names.add("b")
  Console.println(toString(dup.count))
  0
}
