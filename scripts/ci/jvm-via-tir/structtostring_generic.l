//! structtostring_generic.l - structural `toString` of a generic function's instance on TIR (docs/70 phase 3c, D1093):
//! `showIt[T]` stringifies a `T`, instantiated at a record, an `Option[Int]`, a `List[Int]`, a tuple and a scalar.  The
//! instances take the checker's `__lyric_str_*` renderers like a concrete site does, so every function lowers from TIR and
//! prints what the AST path prints; `native-via-tir-e2e.sh` and `jvm-via-tir-e2e.sh` compare both (on the JVM the `List` and tuple instances lower since D1214).
package StructToStringGenericViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

record P {
  x: Int
  y: Int
}

func showIt[T](v: in T): String {
  toString(v)
}

func twice[T](v: in T): String {
  "<" + showIt(v) + "|${v}>"
}

func main(): Unit {
  val xs: List[Int] = newList()
  xs.add(1)
  xs.add(2)
  println(showIt(P(x = 1, y = 2)))
  println(showIt(xs))
  println(showIt(Some(value = 1)))
  println(showIt(5))
  println(showIt((1, "a")))
  println(twice(P(x = 3, y = 4)))
}
