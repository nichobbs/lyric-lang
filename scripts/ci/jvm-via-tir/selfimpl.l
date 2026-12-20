//! selfimpl.l - an `impl` method whose interface signature mentions `Self`, lowered from TIR on the JVM (docs/70 phase 4b, D1221): the
//! AST lowering erases `Self` in the descriptor to `Object` so the method overrides the interface's, and the TIR lowering declares
//! the same descriptor, narrowing the parameter to the target class on entry.
package Fixtures.SelfImplViaTir

import Std.Core
import Std.Console as Console

interface Pick {
  func pk(self: in Self, other: in Self, c: in Bool): Self
}

record Acc {
  n: Int
}

record Pair {
  a: Int
  b: Int
}

impl Pick for Acc {
  func pk(self: in Self, other: in Self, c: in Bool): Self {
    if c {
      self
    } else {
      Acc(n = other.n + self.n)
    }
  }
}

impl Pick for Pair {
  func pk(self: in Self, other: in Self, c: in Bool): Self {
    if c {
      other
    } else {
      self
    }
  }
}

func main(): Unit {
  Console.println(toString(Acc(n = 1).pk(Acc(n = 2), false).n))
  Console.println(toString(Acc(n = 1).pk(Acc(n = 2), true).n))
  Console.println(toString(Pair(a = 1, b = 2).pk(Pair(a = 3, b = 4), true).b))
}
