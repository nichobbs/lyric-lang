//! genericopaque.l - generic opaque types (docs/70 phase 4b part 13, D1262): applied to arguments they are an `Object` in a descriptor like a
//! generic record, a primitive payload is boxed into a field of the type parameter and unboxed or cast back out of its accessor, and a `var`
//! field is written through its setter.
package GenericOpaqueViaTirJvm

import Std.Core
import Std.Console

pub opaque type Opq[T] {
  v: T
}

pub opaque type Pair[A, B] {
  first: A
  var second: B
}

pub func Opq.get[T](self: in Opq[T]): T = self.v

pub func Pair.swapCount[A, B](self: in Pair[A, B], next: in B): Int {
  self.second = next
  1
}

pub func Pair.readSecond[A, B](self: in Pair[A, B]): B = self.second

func main(): Unit {
  val o: Opq[Int] = Opq(v = 5)
  println(toString(o.get()))
  val p: Pair[Int, String] = Pair(first = 1, second = "a")
  println(toString(p.swapCount("b")))
  println(p.readSecond())
}
