package LinkApp

import Std.Core
import Std.Collections
import LinkLib

func main(): Int {
  println(toString(answer()))
  println(toString(twice(21)))
  println(showInt(7))
  println(showStr("x"))
  val xs: List[Int] = newList()
  xs.add(1)
  xs.add(2)
  println(toString(total(xs, 10)))
  println(toString(lift(5, { n -> n + 1 })))
  0
}
