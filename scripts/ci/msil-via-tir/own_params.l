package OwnParamsFixture

import Std.Core

ref record Box[T] {
  var v: T

  func mapTo[U](self: in Box[T], f: (T) -> U): Box[U] {
    Box(v = f(self.v))
  }

  func pairWith[U](self: in Box[T], other: in U): String {
    toString(self.v) + "/" + toString(other)
  }
}

func main(): Int {
  val b = Box(v = 4)
  val c = b.mapTo({ x: Int -> toString(x + 1) })
  println(c.v)
  val d = c.mapTo({ s: String -> s.length })
  println(toString(d.v))
  println(b.pairWith("k"))
  println(c.pairWith(true))
  println(c.pairWith(3))
  0
}
