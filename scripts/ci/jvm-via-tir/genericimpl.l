//! genericimpl.l - `impl[T] I for R[T]` members called directly on an instance (docs/70 phase 4b part 13, D1262): the key of the member
//! writes the type's parameters (`Pair[T]::$impl(Shows)::first()`), and the class they belong to is the type's name.
package GenericImplViaTirJvm

import Std.Core
import Std.Console

interface Shows {
  func first(): Int
  func plus(n: in Int): Int
}

record Pair[T] {
  a: Int
  b: T
}

impl[T] Shows for Pair[T] {
  func first(): Int {
    self.a * 2
  }

  func plus(n: in Int): Int {
    self.a + n
  }
}

record Box[T] {
  v: T
}

interface Named {
  func label(): String
}

impl[T] Named for Box[T] {
  func label(): String {
    "box"
  }
}

func viaIface(s: in Shows): Int {
  s.first() + s.plus(1)
}

func main(): Unit {
  val p: Pair[Int] = Pair(a = 4, b = 9)
  println(toString(p.first()))
  println(toString(p.plus(3)))
  val q: Pair[String] = Pair(a = 5, b = "s")
  println(toString(q.first()))
  println(toString(viaIface(p)))
  val b: Box[Int] = Box(v = 1)
  println(b.label())
}
