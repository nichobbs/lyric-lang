//! unitfield.l - a record field of type `Unit`, lowered from TIR on the JVM (docs/70 phase 4b part 16, D1325): the one `Unit` value is a
//! `null` in the field's `Object` slot.
package Fixtures.UnitFieldViaTir

import Std.Core
import Std.Console as Console

record Holder[T] {
  value: T
  tag: Int
}

record Plain {
  u: Unit
  n: Int
}

func tagOf(): Int {
  val h = Holder(value = (), tag = 9)
  h.tag
}

func numOf(): Int {
  val p = Plain(u = (), n = 5)
  p.n
}

func main(): Unit {
  Console.println("tag=" + toString(tagOf()))
  Console.println("num=" + toString(numOf()))
}
