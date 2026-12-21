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
  match Cid.tryFrom("abc") {
    case Ok(c) -> println(c.toString())
    case Err(_) -> println("err")
  }
  println(toString(Box(v = 4).triple()))
  println(toString(Box.triple(Box(v = 5))))
  println(greet("bo"))
  println(greet("bo", "?"))
  println(toString(bump(Box(v = 1)).v))
  note("done")
  println(pad("a"))
  println(pad("a", 2))
  0
}
