//! impls.l - `impl` members and interface calls lowered from TIR on the JVM (docs/70 phase 4b, D946): impl members as
//! instance methods of the target class, calls through the interface (`invokeinterface`) and through the target.
package ImplsViaTirJvm

import Std.Core
import Std.Console as Console

interface Shape {
  func area(self: in Shape): Int
  func describe(self: in Shape, k: in Int): Int
}

record Rect {
  w: Int
  h: Int
}

record Sq {
  s: Int
}

impl Shape for Rect {
  func area(self: in Rect): Int {
    self.w * self.h
  }
  func describe(self: in Rect, k: in Int): Int {
    self.area() + k
  }
}

impl Shape for Sq {
  func area(self: in Sq): Int {
    self.s * self.s
  }
  func describe(self: in Sq, k: in Int): Int {
    self.area() * k
  }
}

func totalArea(a: in Shape, b: in Shape): Int {
  a.area() + b.area()
}

func main(): Unit {
  val r = Rect(w = 3, h = 4)
  val q = Sq(s = 5)
  Console.println(toString(r.area()))
  Console.println(toString(totalArea(r, q)))
  Console.println(toString(r.describe(10)))
  Console.println(toString(q.describe(2)))
}
