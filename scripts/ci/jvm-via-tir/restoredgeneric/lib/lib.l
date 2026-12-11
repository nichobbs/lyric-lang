package Rg.Lib

pub interface Holder[T] {
  func get(self: in Self): T
  func twice(self: in Self, x: in T): T = x
}

pub func readIt(h: in Holder[Int]): Int = h.get()

pub opaque type Win[N: Nat] {
  var cells: array[N, Int]
}

pub func Win.sum[N: Nat](self: in Win[N]): Int {
  var t = 0
  for c in self.cells {
    t = t + c
  }
  t
}

pub func makeWin(a: in Int, b: in Int): Win[2] {
  val xs: array[2, Int] = [a, b]
  Win(cells = xs)
}
