package LinkLib

import Std.Core
import Std.Collections

func scale(n: Int): Int {
  n * 10
}

pub func answer(): Int {
  42
}

pub func twice(n: Int): Int {
  n * 2
}

pub func showInt(n: Int): String {
  "int " + toString(n)
}

pub func showStr(s: String): String {
  "str " + s
}

pub func total(xs: in List[Int], k: Int): Int {
  var sum = 0
  for x in xs {
    sum = sum + x
  }
  sum + k
}

pub func lift[T](x: T, f: (T) -> Int): Int {
  f(x) + scale(2)
}

pub type Cid = String

pub record Box {
  v: Int
}

pub func Box.triple(self: in Box): Int {
  self.v * 3
}

pub func pad(s: String): String {
  s + "."
}

pub func pad(s: String, n: Int): String {
  s + toString(n)
}
