package Bg.App

import Std.Core
import Bg.Lib

record IntBox {
  v: Int
}

impl Holder[Int] for IntBox {
  func get(self: in IntBox): Int = self.v
}

func bump(h: in Holder[Int]): Int = h.twice(h.get() + 1)

func main(): Int {
  val ib = IntBox(v = 4)
  println(toString(readIt(ib)))
  println(toString(bump(ib)))
  println(toString(ib.twice(9)))
  0
}
