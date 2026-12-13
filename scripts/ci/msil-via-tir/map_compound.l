//! map_compound.l - compound assignment to an element of a `Map` (`m[k] += v`) lowers from TIR (docs/70 phase 4c part 19, D1403): the map,
//! the key and the value once, the entry read, combined and stored back, for `Int`, `Long` (with an `Int` right-hand side) and `String`.
package MapCompoundViaTirMsil

import Std.Collections

func main(): Int {
  val counts: Map[String, Int] = newMap()
  counts["a"] = 1
  counts["a"] += 4
  counts["a"] *= 3
  val longs: Map[String, Long] = newMap()
  longs["x"] = 0 - 9
  longs["x"] += 2
  val names: Map[Int, String] = newMap()
  names[1] = "ab"
  names[1] += "cd"
  println(counts["a"])
  println(longs["x"])
  println(names[1])
  0
}
