//! structtostring_generic.l - structural `toString` of a generic function's instance on TIR (docs/70 phase 3c, D1093):
//! `showIt[T]` at a record and an `Int`.  The record instance takes the checker's renderer, so every function lowers from
//! TIR and prints what the AST path prints; `jvm-via-tir-e2e.sh` compares both.  (`List`, `Option` and tuple instances are
//! in the native fixture of the same name: the JVM's instance naming and tuples are not lowered from TIR yet.)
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
  println(showIt(P(x = 1, y = 2)))
  println(showIt(5))
  println(twice(P(x = 3, y = 4)))
}
