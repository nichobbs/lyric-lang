//! methods.l - record-body methods lowered from TIR on the JVM (docs/70 phase 4b, D945): instance methods with `this`
//! in slot 0, calls of them through `invokevirtual`, and methods calling siblings and reading fields.
package MethodsViaTirJvm

import Std.Core
import Std.Console as Console

record Point {
  x: Int
  y: Int

  func sum(self: in Point): Int {
    self.x + self.y
  }

  func scaled(self: in Point, k: in Int): Point {
    Point(x = self.x * k, y = self.y * k)
  }

  func total(self: in Point): Int {
    self.sum() + self.scaled(2).sum()
  }
}

ref record Counter {
  var n: Int

  func bump(self: in Counter, by: in Int): Unit {
    self.n = self.n + by
  }

  func get(self: in Counter): Int {
    self.n
  }

  func plus(self: in Counter, other: in Counter): Int {
    self.get() + other.get()
  }
}

func main(): Unit {
  val p = Point(x = 3, y = 4)
  Console.println(toString(p.sum()))
  Console.println(toString(p.scaled(3).sum()))
  Console.println(toString(p.total()))
  val c = Counter(n = 1)
  c.bump(4)
  c.bump(5)
  val d = Counter(n = 100)
  Console.println(toString(c.get()))
  Console.println(toString(c.plus(d)))
}
