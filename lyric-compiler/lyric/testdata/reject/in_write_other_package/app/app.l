package App

import Std.Core
import Lib as L

func assign(c: in L.Cell): Unit {
  c.n = 7
}

func pass(c: in L.Cell): Unit {
  L.addTo(c.n, 1)
}

func main(): Int {
  0
}
