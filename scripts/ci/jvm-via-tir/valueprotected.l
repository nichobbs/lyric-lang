//! valueprotected.l - a protected type with a type parameter and a value parameter, lowered from TIR on the JVM (docs/70 phase 4b part 18,
//! D1339): `Slots[String, 2]` is the class of its length, `Slots__V2`, whose members take the type parameter erased.
package Fixtures.ValueProtectedViaTir

import Std.Core
import Std.Console as Console

protected type Slots[T, N: Nat] {
  var items: array[N, T]
  var used: Int = 0
  entry put(v: in T): Unit {
    items[used] = v
    used = used + 1
  }
  func first(): T = items[0]
  func size(): Int = N
}

func main(): Unit {
  val names: array[2, String] = ["", ""]
  val s = Slots(items = names)
  s.put("a")
  s.put("b")
  Console.println("first=" + s.first())
  Console.println("size=" + toString(s.size()))
  val nums: array[3, Long] = [0i64, 0i64, 0i64]
  val n = Slots(items = nums)
  n.put(9i64)
  Console.println("long=" + toString(n.first()))
}
