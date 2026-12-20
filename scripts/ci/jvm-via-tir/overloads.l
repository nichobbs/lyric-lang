//! overloads.l - calls the TIR lowering links by the AST lowering's names (docs/70 phase 4b part 13, D1260): the instances of a
//! generic function that is not the first of a same-package overload set (`two__o1__String`), the `Option` and `Result` predicates
//! and `unwrapOr` of Std.Core (inlined, as the AST lowering does: the generic bodies are no JVM methods), and calls of a method or
//! an `impl` member that take an `inout` argument.
package OverloadsViaTirJvm

import Std.Core
import Std.Console as Console

func two[T](x: in T): Int {
  1
}

func two[T](x: in T, y: in T): Int {
  2
}

record Cell {
  var n: Int
}

interface Swapper {
  func takeFrom(self: in Self, other: inout Self, w: in () -> Unit): Unit
}

impl Swapper for Cell {
  func takeFrom(self: in Self, other: inout Self, w: in () -> Unit): Unit {
    w()
    other.n = other.n + self.n
  }
}

record Other {
  tag: Int

  func takeFrom(self: in Other, x: inout Cell, w: in () -> Unit): Unit {
    w()
    x.n = x.n + self.tag
  }
}

record Acc {
  base: Int

  func add(self: in Acc, a: in Int): Int {
    self.base + a
  }

  func add(self: in Acc, a: in Int, b: in Int): Int {
    self.base + a + b
  }
}

func predicates(): Int {
  val some: Option[String] = Some(value = "a")
  val none: Option[String] = None
  val ok: Result[Int, String] = Ok(value = 1)
  val bad: Result[Int, String] = Err(error = "no")
  var n = 0
  if isSome(some) {
    n = n + 1
  }
  if isNone(none) {
    n = n + 10
  }
  if isOk(ok) {
    n = n + 100
  }
  if isErr(bad) {
    n = n + 1000
  }
  n + unwrapOr(some, "z").length + unwrapOr(none, "zz").length
}

func main(): Unit {
  Console.println(toString(two("a")))
  Console.println(toString(two("a", "b")))
  Console.println(toString(two(5)))
  Console.println(toString(predicates()))
  val a = Cell(n = 2)
  var b = Cell(n = 5)
  a.takeFrom(b, { -> Console.println("w") })
  Console.println(toString(b.n))
  val o = Other(tag = 3)
  o.takeFrom(b, { -> Console.println("w2") })
  Console.println(toString(b.n))
  val acc = Acc(base = 100)
  Console.println(toString(acc.add(1)))
  Console.println(toString(acc.add(1, 2)))
}
