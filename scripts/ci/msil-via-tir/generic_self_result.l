package GenericSelfResultFixture

import Std.Core

record Box[T] {
  value: T
}

interface Mergeable {
  func pickSelf(useMine: in Bool, other: in Self): Self
  func twice(other: in Self): Self
}

impl[T] Mergeable for Box[T] {
  func pickSelf(useMine: in Bool, other: in Self): Self {
    var x: T
    if useMine {
      x = self.value
    } else {
      x = other.value
    }
    Box(value = x)
  }

  func twice(other: in Self): Self {
    val v: T = pickSelf(false, other).value
    Box(value = v)
  }
}

func main(): Int {
  val a: Box[Int] = Box(value = 1)
  val b: Box[Int] = Box(value = 2)
  println(toString(a.twice(b).value))
  val s: Box[String] = Box(value = "x")
  val t: Box[String] = Box(value = "y")
  println(s.twice(t).value)
  0
}
