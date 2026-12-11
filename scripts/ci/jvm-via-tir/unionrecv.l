//! unionrecv.l - a method call on a union receiver, lowered from TIR on the JVM (docs/70 phase 4b part 18, D1339): the union's base is an
//! interface of the code generator's, so a method of its `impl` and a default method it inherits are `invokeinterface` calls on the value.
package Fixtures.UnionRecvViaTir

import Std.Core
import Std.Console as Console

interface Sized {
  func size(self: in Self): Int
  func doubled(self: in Self): Int = size() * 2
}

union Shape {
  case Circle(r: Int)
  case Sq(s: Int)
}

impl Sized for Shape {
  func size(self: in Shape): Int = match self {
    case Circle(r) -> r
    case Sq(s) -> s * s
  }
}

func main(): Unit {
  val s: Shape = Sq(s = 3)
  Console.println("doubled=" + toString(s.doubled()))
  Console.println("size=" + toString(Circle(r = 5).size()))
}
