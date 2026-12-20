//! opaqueinout.l - a `var` field of an opaque type passed as an `inout` argument, lowered from TIR on the JVM (docs/70 phase 4b part 14,
//! D1263): the place reference reads and writes the field through the type's `$name()` accessor and `$name(v)` setter.
package Fixtures.OpaqueInoutViaTir

import Std.Core
import Std.Console as Console

pub opaque type Counter {
  var count: Int
  label: String
}

func make(): Counter {
  Counter(count = 0, label = "c")
}

func bump(x: inout Int): Unit {
  x = x + 1
}

func bumpThrice(c: in Counter): Unit {
  bump(c.count)
  bump(c.count)
  bump(c.count)
}

func describe(c: in Counter): String {
  c.label + "=" + toString(c.count)
}

func main(): Int {
  val c = make()
  bumpThrice(c)
  Console.println(describe(c))
  0
}
