package ErasedApp

import Std.Core
import ErasedLib

func main(): Int {
  val b = box(4)
  val c = b.mapTo({ x: Int -> toString(x + 1) })
  println(c.v)
  val d = c.mapTo({ s: String -> s.length })
  println(toString(d.v))
  println(b.pairWith("k"))
  println(c.pairWith(7))
  println(c.pairWith(3))
  0
}
