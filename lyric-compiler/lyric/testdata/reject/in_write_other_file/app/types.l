package App

import Std.Core

pub record Cell {
  pub var n: Int
}

pub func addTo(x: inout Int, d: in Int): Unit {
  x = x + d
}
