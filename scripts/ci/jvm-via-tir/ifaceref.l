//! ifaceref.l - an interface method with `out` and `inout` parameters called through the interface (docs/70 phase 4b part 13, D1262): the
//! places go as reference objects through `invokeinterface`.
package IfaceRefViaTirJvm

import Std.Core
import Std.Console

interface Bumper {
  func bump(self: in Self, n: inout Int, by: in Int): Unit
  func name(self: in Self): String
}

record Step {
  size: Int
}

impl Bumper for Step {
  func bump(self: in Self, n: inout Int, by: in Int): Unit {
    n = n + self.size * by
  }

  func name(self: in Self): String {
    "step"
  }
}

func through(b: in Bumper, total: inout Int): Unit {
  b.bump(total, 2)
  b.bump(total, 3)
}

func main(): Unit {
  val s = Step(size = 10)
  var t = 1
  through(s, t)
  println(toString(t))
  val b: Bumper = s
  println(b.name())
}
