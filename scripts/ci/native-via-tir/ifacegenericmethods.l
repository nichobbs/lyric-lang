//! ifacegenericmethods.l - methods with type parameters of their own called through an interface
//! (docs/70 phase 4a, N0007, #7791): one vtable slot per closed type argument list, inferred and
//! explicit, over two heap implementors and a reference-typed argument.
package IfaceGenericMethods

import Std.Core
import Std.Console as Console

interface Mapper {
  func map[U](self: in Self, d: in U): U
  func twice[U](self: in Self, a: in U, b: in U): Int
  func plain(self: in Self): Int
}

record A {
  var n: Int
}

record B {
  var s: String
}

record Tag {
  label: String
}

impl Mapper for A {
  func map[U](self: in A, d: in U): U = d
  func twice[U](self: in A, a: in U, b: in U): Int = self.n * 2
  func plain(self: in A): Int = self.n
}

impl Mapper for B {
  func map[U](self: in B, d: in U): U = d
  func twice[U](self: in B, a: in U, b: in U): Int = self.s.length
  func plain(self: in B): Int = self.s.length
}

func viaInt(m: in Mapper): Int = m.map(5)

func viaString(m: in Mapper): String = m.map[String]("x")

func viaTag(m: in Mapper): String = m.map(Tag(label = "t")).label

func both(m: in Mapper): Int = m.twice(1, 2) + m.twice("a", "b") + m.plain()

func main(): Unit {
  println(toString(viaInt(A(n = 1))))
  println(toString(viaInt(B(s = "bb"))))
  println(viaString(A(n = 2)))
  println(viaString(B(s = "q")))
  println(viaTag(A(n = 3)))
  println(toString(both(A(n = 4))))
  println(toString(both(B(s = "xyz"))))
}
