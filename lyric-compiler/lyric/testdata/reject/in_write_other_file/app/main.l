package App

import Std.Core

func assign(c: in Cell): Unit {
  c.n = 7
}

func pass(c: in Cell): Unit {
  addTo(c.n, 1)
}

func main(): Int {
  0
}
