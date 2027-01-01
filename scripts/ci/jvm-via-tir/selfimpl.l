//! selfimpl.l - an `impl` method whose interface signature mentions `Self`, lowered from TIR on the JVM (docs/70 phase 4b, D1221): the
//! method declares the target class in its descriptor and a synthetic bridge with the interface's erased descriptor forwards to it
//! (#8894), so both a call on the record and one through the interface reach it.
package Fixtures.SelfImplViaTir

import Std.Core
import Std.Console as Console

interface Pick {
  func pk(self: in Self, other: in Self, c: in Bool): Self
}

record Acc {
  n: Int

  // A method of the type's own body that names `Self` keeps `Object` for it.
  func plus(self: in Self, other: in Self): Self {
    Acc(n = self.n + other.n)
  }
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

interface Take {
  func take(self: in Self, other: in Self): Int
}

protected type Cell {
  var n: Int = 0
}

// A protected type takes its `impl` methods as entries with the interface's own descriptor, on a direct call too.
impl Take for Cell {
  func take(self: in Self, other: in Self): Int {
    n = n + 1
    n
  }
}

func main(): Unit {
  Console.println(toString(Acc(n = 1).pk(Acc(n = 2), false).n))
  Console.println(toString(Acc(n = 1).pk(Acc(n = 2), true).n))
  Console.println(toString(Pair(a = 1, b = 2).pk(Pair(a = 3, b = 4), true).b))
  Console.println(toString(Acc(n = 5).plus(Acc(n = 6)).n))
  val cell = Cell()
  val other = Cell()
  Console.println(toString(cell.take(other)))
  val t: Take = cell
  Console.println(toString(t.take(other)))
}
