//! identityeq.l - `==` and `!=` on a record with identity (docs/70 phase 4a, D895): a `ref record` (or one with a `var` field)
//! compares by pointer (D157), written directly or at a type parameter bound to it. Two records with equal fields
//! are different, an alias of one is the same. `native-via-tir-e2e.sh` requires every function from TIR, the same
//! output as the AST path, and a clean AddressSanitizer run.
package IdentityEqViaTir

import Std.Core
import Std.Console as Console

ref record Cell {
  var n: Int
  tag: String
}

func same[T](a: in T, b: in T): Bool {
  a == b
}

func differ[T](a: in T, b: in T): Bool {
  a != b
}

func direct(a: in Cell, b: in Cell): Bool {
  a == b
}

func main(): Unit {
  val x = Cell(n = 1, tag = "t")
  val y = Cell(n = 1, tag = "t")
  val alias = x
  println(toString(direct(x, y)))
  println(toString(direct(x, alias)))
  println(toString(same(x, y)))
  println(toString(same(x, alias)))
  println(toString(differ(x, y)))
  println(toString(differ(x, alias)))
  alias.n = 5
  println(toString(x.n))
}
