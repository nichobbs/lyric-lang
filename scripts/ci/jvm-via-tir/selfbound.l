//! selfbound.l - a bound call of an interface method that takes and returns `Self` lowered from TIR on the JVM (docs/70 phase 3c, D1230).  `jvm-via-tir-e2e.sh` runs it both ways.
package SelfBoundViaTirJvm

import Std.Core
import Std.Console as Console

interface Pick {
  func pk(self: in Self, other: in Self, c: in Bool): Self
}

record Acc {
  n: Int
}

impl Pick for Acc {
  func pk(self: in Self, other: in Self, c: in Bool): Self {
    if c { self } else { Acc(n = other.n + self.n) }
  }
}

func viaBound[T](x: in T, y: in T, c: in Bool): T where T: Pick = x.pk(y, c)

func main(): Int {
  Console.println(toString(viaBound(Acc(n = 5), Acc(n = 6), false).n))
  Console.println(toString(viaBound(Acc(n = 5), Acc(n = 6), true).n))
  0
}
