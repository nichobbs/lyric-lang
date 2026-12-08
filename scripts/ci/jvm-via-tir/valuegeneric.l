//! valuegeneric.l - a record with a value type argument and an array field, lowered from TIR on the JVM (docs/70 phase 4b, D1199): the
//! field of a generic record's `array[N, T]` is an `ArrayList` in the class, so a typed array written to it is converted, a read of it is a
//! fresh typed array, and an element written through it is set in the list the record holds.  An instance over a value argument is named
//! `V<n>` (`first[3, Int]`, D1247), and one over a bound array length writes its own copy of the array (`doubledOf[3]`, D1231).
package Fixtures.ValueGenericViaTir

import Std.Core
import Std.Console as Console

ref record Ring[N: Int, T] {
  var items: array[N, T]
}

record Box[T] {
  v: T
}

func make(): Ring[3, Int] = Ring(items = [7, 8, 9])

func sum(r: in Ring[3, Int]): Int {
  var total = 0
  for x in r.items {
    total = total + x
  }
  total
}

func bump(r: in Ring[3, Int]): Int {
  r.items[1] = 50
  r.items[1]
}

func second(b: in Box[array[2, Int]]): Int {
  b.v[1]
}

func first[N: Int, T](r: in Ring[N, T]): T = r.items[0]

func doubledOf[N: Nat](a: in array[N, Int]): array[N, Int] {
  var r = a
  for i in 0 ..< N {
    r[i] = a[i] * 2
  }
  r
}

func main(): Unit {
  val r: Ring[3, Int] = make()
  Console.println(toString(sum(r)))
  Console.println(toString(bump(r)))
  Console.println(toString(sum(r)))
  val b: Box[array[2, Int]] = Box(v = [4, 5])
  Console.println(toString(second(b)))
  Console.println(toString(first(r)))
  val a: array[3, Int] = [1, 2, 3]
  val d = doubledOf(a)
  Console.println(toString(d[2]))
  Console.println(toString(a[0]))
}
