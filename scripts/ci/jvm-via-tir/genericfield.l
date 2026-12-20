//! genericfield.l - an `out` or `inout` argument that is a field of a generic record, lowered from TIR on the JVM (docs/70 phase 4b part 18, D1339):
//! the field holds the erased `Object`, and the reference to it at `Int` or `String` boxes what it is given and unboxes what it reads.
package Fixtures.GenericFieldViaTir

import Std.Core
import Std.Console as Console

ref record Box[T] {
  var v: T
}

func bump(x: inout Int): Unit {
  x = x + 1
}

func setS(s: out String): Unit {
  s = "set"
}

func run(): Int {
  val b = Box(v = 4)
  bump(b.v)
  bump(b.v)
  b.v
}

func runS(): String {
  val b = Box(v = "a")
  setS(b.v)
  b.v
}

func main(): Unit {
  Console.println("v=" + toString(run()))
  Console.println("s=" + runS())
}
