//! opaques.l - an opaque type of the package, constructed and read from TIR on the JVM (docs/70 phase 4b, D1113): the
//! constructor takes the fields in order and a field read goes through the `$name()` accessor.
package Fixtures.OpaquesViaTir

import Std.Core
import Std.Console as Console

pub opaque type Counter {
  count: Int
  label: String
  tag: Byte
}

func make(n: in Int, s: in String): Counter {
  Counter(count = n, label = s, tag = 250u8)
}

func total(a: in Counter, b: in Counter): Int {
  a.count + b.count
}

func describe(c: in Counter): String {
  c.label + "=" + toString(c.count)
}

func tagged(c: in Counter): Int {
  c.tag.toInt()
}

func main(): Int {
  val a = make(3, "a")
  val b = make(4, "b")
  Console.println(toString(total(a, b)))
  Console.println(describe(b))
  Console.println(toString(tagged(a)))
  0
}
