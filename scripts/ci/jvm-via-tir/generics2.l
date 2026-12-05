//! generics2.l - the members of a generic type and calls of them lowered from TIR on the JVM (docs/70 phase 4b, D1022): a method of
//! `Box[T]` is lowered once with `T` as the `Object` every generic signature erases it to, and a call on a `Box[Int]` casts the receiver and
//! unerases the result.  `jvm-via-tir-e2e.sh` runs it both ways.
package Generics2ViaTirJvm

import Std.Core
import Std.Collections
import Std.Console as Console

record Box[T] {
  v: T

  func get(self: in Box[T]): T {
    self.v
  }

  func replace(self: in Box[T], x: in T): Box[T] {
    Box(v = x)
  }
}

func unwrap[T](b: in Box[T]): T {
  b.v
}

func firstOr[T](xs: in List[T], d: in T): T {
  if xs.count > 0 {
    xs[0]
  } else {
    d
  }
}

func main(): Int {
  val b = Box(v = 5)
  Console.println(toString(b.get()))
  Console.println(toString(b.replace(8).get()))
  Console.println(toString(unwrap(b)))
  val s = Box(v = "hi")
  Console.println(s.get() + "!")
  val xs: List[Int] = newList()
  Console.println(toString(firstOr(xs, 9)))
  0
}
