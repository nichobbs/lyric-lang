//! generic_members.l - the bodies of the members of a generic type lowered from TIR on dotnet (docs/70 phase 4c part 16, D1312): a
//! method declared in a generic record's body and the members of an `impl` of a generic interface for a generic record and a
//! generic union, written over the type's own parameters (`!0` of the class).  Values of the parameter type are moved (fields,
//! locals, arguments, results), never computed on.  `msil-via-tir-e2e.sh` runs it both ways.
package GenericMembersViaTirMsil

import Std.Core

interface Holder[T] {
  func get(self: in Self): T
  func put(self: in Self, x: in T): Unit
}

ref record Box[T] {
  var v: T

  func peek(self: in Box[T]): T = self.v

  func again(self: in Box[T]): T {
    val same = { x: T -> x }
    same(self.v)
  }

  func swap(self: in Box[T], x: in T): T {
    val prev = self.v
    self.v = x
    prev
  }
}

impl[T] Holder[T] for Box[T] {
  func get(self: in Box[T]): T = self.v
  func put(self: in Box[T], x: in T): Unit {
    self.v = x
  }
}

union Wrap[T] {
  case One(v: T)
  case Two(a: T, b: T)
}

impl[T] Holder[T] for Wrap[T] {
  func get(self: in Wrap[T]): T = match self { case One(v) -> v; case Two(a, _) -> a }
  func put(self: in Wrap[T], x: in T): Unit {
  }
}

func readAny[T](h: in Holder[T]): T = h.get()

func main(): Int {
  val i = Box(v = 5)
  val s = Box(v = "five")
  println(toString(i.peek()))
  println(s.swap("six"))
  println(s.peek())
  s.put("seven")
  println(s.get())
  val ri: Int = readAny(i)
  println(toString(ri))
  val w: Wrap[Int] = Two(a = 8, b = 9)
  val rw: Int = readAny(w)
  println(toString(rw))
  println(toString(i.again()))
  0
}
