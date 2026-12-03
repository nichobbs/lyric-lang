package App

import Std.Core
import Std.Collections

func take(m: in Map[String, String]): Int {
  m.count
}

func main(): Int {
  val m: Map[String, Int] = newMap()
  m.add("a", 1)
  take(m)
}
