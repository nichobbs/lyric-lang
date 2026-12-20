//! generic_ifaces.l - generic interfaces and their impls lowered from TIR on dotnet (docs/70 phase 4c part 16, D1299): a closed
//! generic interface (`Holder[Int]`) as a parameter type, a call through it (a `callvirt` of a MemberRef parented at the closed
//! instantiation), an `impl` of a generic interface for a non-generic record, a generic `impl` over a generic record and a generic
//! union (called on a closed receiver), a two-parameter interface and a default method.  The instances of `readAny` the AST
//! monomorphiser copies stay on the AST path.  `msil-via-tir-e2e.sh` runs it both ways.
package GenericIfacesViaTirMsil

import Std.Core
import Std.Collections

interface Holder[T] {
  func get(self: in Self): T
  func put(self: in Self, x: in T): Unit
}

interface Mapper[A, B] {
  func apply(self: in Self, x: in A): B
}

interface Named[T] {
  func label(self: in Self): String
  func tagged(self: in Self, x: in T): String = label() + ":" + "tagged"
}

ref record IntBox {
  var v: Int
}

ref record Box[T] {
  var v: T
}

impl Holder[Int] for IntBox {
  func get(self: in IntBox): Int = self.v
  func put(self: in IntBox, x: in Int): Unit {
    self.v = x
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

record Doubler {
  k: Int
}

impl Mapper[Int, String] for Doubler {
  func apply(self: in Doubler, x: in Int): String = toString(x * self.k)
}

record Label {
  s: String
}

impl Named[Int] for Label {
  func label(self: in Label): String = self.s
}

func readIt(h: in Holder[Int]): Int = h.get()

func bump(h: in Holder[Int]): Int {
  h.put(h.get() + 1)
  h.get()
}

func readAny[T](h: in Holder[T]): T = h.get()

func through(m: in Mapper[Int, String], x: in Int): String = m.apply(x)

func main(): Int {
  val b = IntBox(v = 40)
  println(toString(readIt(b)))
  println(toString(bump(b)))
  val i = Box(v = 5)
  val s = Box(v = "five")
  val ri: Int = readAny(i)
  println(toString(ri))
  val rs: String = readAny(s)
  println(rs)
  s.put("six")
  println(s.get())
  val w: Wrap[Int] = Two(a = 8, b = 9)
  val rw: Int = readAny(w)
  println(toString(rw))
  val d = Doubler(k = 3)
  println(through(d, 5))
  val l = Label(s = "lbl")
  println(l.label())
  println(l.tagged(3))
  0
}
