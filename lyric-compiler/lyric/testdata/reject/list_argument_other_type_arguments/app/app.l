package App

import Std.Core
import Std.Collections

func take(xs: in List[String]): Int {
  xs.count
}

func main(): Int {
  val xs: List[Int] = newList()
  xs.add(1)
  take(xs)
}
