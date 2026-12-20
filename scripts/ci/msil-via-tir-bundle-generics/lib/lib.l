package Bg.Lib

pub interface Holder[T] {
  func get(self: in Self): T
  func twice(self: in Self, x: in T): T = x
}

pub func readIt(h: in Holder[Int]): Int = h.get()
