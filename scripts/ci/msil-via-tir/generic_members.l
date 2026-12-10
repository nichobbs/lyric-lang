//! generic_members.l - the bodies of the members of a generic type lowered from TIR on dotnet (docs/70 phase 4c part 16, D1312): a
//! method declared in a generic record's body and the members of an `impl` of a generic interface for a generic record and a
//! generic union, written over the type's own parameters (`!0` of the class).  Values of the parameter type are moved (fields,
//! locals, arguments, results) and compared and rendered (`==`, `toString`, D1318); a lambda in such a member (D1314) is hosted by a closure class generic over the
//! same parameters, and a captured `var` of type `T` by a cell class generic over them.  `msil-via-tir-e2e.sh` runs it both ways.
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

  func counted(self: in Box[T], x: in T): Int {
    var n = 0
    val bump = { y: T -> n = n + 1 }
    bump(self.v)
    bump(x)
    n
  }

  func latest(self: in Box[T], x: in T): T {
    var last = self.v
    val set = { y: T -> last = y }
    set(x)
    last
  }

  func nestedPass(self: in Box[T]): T {
    val k = self.v
    val outer = { y: T -> val inner = { z: T -> k }; inner(y) }
    outer(self.v)
  }

  func same(self: in Box[T], other: in Box[T]): Bool = self.v == other.v

  func show(self: in Box[T]): String = toString(self.v)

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
  println(toString(i.counted(1)))
  println(s.latest("z"))
  println(toString(i.nestedPass()))
  println(s.nestedPass())
  println(toString(i.same(Box(v = 5))))
  println(s.show())
  println(i.show())
  0
}
