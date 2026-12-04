//! compound.l - compound assignment lowered from TIR on the JVM (docs/70 phase 4b, D1086): `+=` and its kin on a record field,
//! on an element of a typed primitive array (the array and index evaluated once) and `+=` on a `String`, local or field.
package Fixtures.CompoundViaTir

import Std.Core
import Std.Console as Console

ref record Counter {
  var hits: Int
  var total: Long
  var label: String
}

func tally(c: in Counter, n: in Int): Unit {
  c.hits += n
  c.hits *= 2
  c.total += 10000000000
  c.total -= 1
  c.label += "!"
  c.label += toString(n)
}

func slots(): Int {
  var a: array[3, Int] = [1, 2, 3]
  var i = 0
  a[i] += 10
  a[2] *= 7
  i = 1
  a[i] -= 5
  a[0] + a[1] + a[2]
}

func joined(): String {
  var s = "a"
  s += "b"
  s += toString(3)
  s
}

func main(): Int {
  val c = Counter(hits = 1, total = 5, label = "x")
  tally(c, 4)
  Console.println(toString(c.hits))
  Console.println(toString(c.total))
  Console.println(c.label)
  Console.println(toString(slots()))
  Console.println(joined())
  0
}
