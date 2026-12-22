//! layoutgeniface.l - a generic interface implemented by a record and a union at layout-divergent arguments (docs/70 §9.5, D1557):
//! members taking and returning the type parameter, a non-parameter result, and calls through the closed interface type.
//! `msil-via-tir-e2e.sh` runs it (and `jvm-via-tir-e2e.sh` runs its copy in `scripts/ci/jvm-via-tir/`).
package LayoutGenIface

import Std.Core

interface Holder[T] {
  func get(self: in Self): T
  func same(self: in Self, other: in T): Bool
  func tag(self: in Self, prefix: in String): String
}

record Box[T] {
  value: T
}

union Wrap[T] {
  case One(v: T)
  case Empty
}

impl[T] Holder[T] for Box[T] {
  func get(self: in Box[T]): T = self.value
  func same(self: in Box[T], other: in T): Bool = self.value == other
  func tag(self: in Box[T], prefix: in String): String = prefix + toString(self.value)
}

impl[T] Holder[T] for Wrap[T] {
  func get(self: in Wrap[T]): T = match self { case One(v) -> v; case Empty -> panic("empty") }
  func same(self: in Wrap[T], other: in T): Bool = match self { case One(v) -> v == other; case Empty -> false }
  func tag(self: in Wrap[T], prefix: in String): String = match self { case One(v) -> prefix + toString(v); case Empty -> prefix + "-" }
}

func readUInt(h: in Holder[UInt]): UInt = h.get()

func check64(h: in Holder[ULong]): String = h.tag("u:")

func main(): Int {
  val b = Box(value = 3000000000u32)
  println(toString(readUInt(b)))
  println(toString(b.same(3000000000u32)))
  val h: Holder[UInt] = b
  println(h.tag("i"))
  println(toString(h.same(1u32)))
  println(check64(Box(value = 18446744073709551615u64)))
  val w: Wrap[UInt] = One(v = 4000000000u32)
  println(toString(readUInt(w)))
  val e: Wrap[UInt] = Empty
  println(e.tag("w"))
  val i = Box(value = 5)
  println(i.tag("n"))
  0
}
