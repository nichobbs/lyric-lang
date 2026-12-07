//! valuegeneric.l - a record with a value type argument and an array field, lowered from TIR on the JVM (docs/70 phase 4b, D1199): the
//! field of a generic record's `array[N, T]` is an `ArrayList` in the class, so a typed array written to it is converted, and read from
//! it is converted back, as the AST lowering does; the instance `first[3, Int]` is named as `Lyric.Mono` names it (`first__V3__Int`).
package Fixtures.ValueGenericViaTir

import Std.Core
import Std.Console as Console

record Ring[N: Int, T] {
  items: array[N, T]
}

record Box[T] {
  v: T
}

func first[N: Int, T](r: in Ring[N, T]): T {
  r.items[0]
}

func make(): Ring[3, Int] = Ring(items = [7, 8, 9])

func sum(r: in Ring[3, Int]): Int {
  var total = 0
  for x in r.items {
    total = total + x
  }
  total
}

func second(b: in Box[array[2, Int]]): Int {
  b.v[1]
}

func main(): Unit {
  val r: Ring[3, Int] = make()
  Console.println(toString(first(r)))
  Console.println(toString(sum(r)))
  val b: Box[array[2, Int]] = Box(v = [4, 5])
  Console.println(toString(second(b)))
}
