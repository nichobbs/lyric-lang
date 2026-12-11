package Rg.App

import Std.Core
import Rg.Lib

record IntBox {
  v: Int
}

impl Holder[Int] for IntBox {
  func get(self: in IntBox): Int = self.v
}

record Box[T] {
  v: T
}

impl[T] Holder[T] for Box[T] {
  func get(self: in Box[T]): T = self.v
}

func bump(h: in Holder[Int]): Int = h.twice(h.get() + 1)

func main(): Int {
  val b = IntBox(v = 3)
  println(toString(readIt(b)))
  println(toString(bump(b)))
  println(toString(IntBox(v = 1).twice(9)))
  val s: Box[String] = Box(v = "a")
  println(s.twice("z"))
  val w: Win[2] = makeWin(3, 4)
  println(toString(w.sum() + makeWin(1, 1).sum()))
  0
}
