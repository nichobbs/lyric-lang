//! recordeqargs.l - `==` written at a type parameter and bound to a generic record whose argument is a `Double`, a `List` or a record of them (docs/70 phase 3c, #9500):
//! the record compares field by field, a `Float`/`Double` leaf by the `NaN` rule of D172 (two `NaN` are equal) and a `List` by contents.  The same program runs on every target.
package RecordEqArgsViaTirNative

import Std.Core
import Std.Collections
import Std.Console as Console

record Box[T] {
  value: T
}

record Pair[A, B] {
  a: A
  b: B
}

func same[T](a: in T, b: in T): Bool {
  a == b
}

func differ[T](a: in T, b: in T): Bool {
  a != b
}

func main(): Int {
  val nan = 0.0 / 0.0
  println(toString(same(Box(value = 1.5), Box(value = 1.5))))
  println(toString(same(Box(value = nan), Box(value = nan))))
  println(toString(differ(Box(value = nan), Box(value = nan))))
  println(toString(same(Box(value = 1.5), Box(value = 2.5))))
  println(toString(same(Pair(a = 1, b = nan), Pair(a = 1, b = nan))))
  println(toString(same(Pair(a = 1, b = 2.0), Pair(a = 1, b = 3.0))))
  val l1: List[Int] = newList()
  l1.add(1)
  l1.add(2)
  val l2: List[Int] = newList()
  l2.add(1)
  l2.add(2)
  val l3: List[Int] = newList()
  l3.add(1)
  l3.add(3)
  println(toString(same(l1, l2)))
  println(toString(same(l1, l3)))
  println(toString(differ(l1, l3)))
  println(toString(same(Box(value = l1), Box(value = l2))))
  println(toString(same(Box(value = l1), Box(value = l3))))
  println(toString(same(Box(value = Box(value = nan)), Box(value = Box(value = nan)))))
  println(toString(same(Box(value = 1), Box(value = 1))))
  0
}
