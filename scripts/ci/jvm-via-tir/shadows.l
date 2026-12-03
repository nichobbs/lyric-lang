//! shadows.l - a bare call that a sibling method shadows (#9577, D959) and an interface call next to it: a record method
//! `probe` and a free function `probe`, called as `probe()` in the record's body, is the method (the method wins), and
//! both lower from TIR.  `jvm-via-tir-e2e.sh` builds it both ways and requires the same output.
package ShadowsViaTirJvm

import Std.Core
import Std.Console as Console

func probe(): Int {
  1
}

interface Named {
  func label(self: in Named): Int
}

record Holder {
  n: Int

  func probe(self: in Holder): Int {
    2
  }

  func viaBare(self: in Holder): Int {
    probe()
  }
}

impl Named for Holder {
  func label(self: in Holder): Int {
    self.n + 200
  }
}

func useNamed(x: in Named): Int {
  x.label()
}

func main(): Unit {
  val h = Holder(n = 5)
  Console.println(toString(h.viaBare()))
  Console.println(toString(probe()))
  Console.println(toString(useNamed(h)))
}
