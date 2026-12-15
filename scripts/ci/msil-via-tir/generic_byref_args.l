package GenericByrefArgsFixture

import Std.Core

record Box[T] {
  v: T
  func take(self: in Box[T], x: inout T): Unit {
    x = self.v
  }
  func swapIn(self: in Box[T], x: inout T, y: in T): T {
    val prev = x
    x = y
    prev
  }
}

func main(): Int {
  var n = 0
  Box(v = 7).take(n)
  println(toString(n))
  var s = "a"
  Box(v = "b").take(s)
  println(s)
  var m = 5
  val prev = Box(v = 0).swapIn(m, 9)
  println(toString(prev) + "/" + toString(m))
  0
}
