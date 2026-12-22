//! layoutsig.l - signatures and record fields that name a layout-instance type (#10291): parameters, results and a field of
//! `Handle[UInt]`, `Wrap[UInt]` and `Handle[ULong]`.  `msil-via-tir-e2e.sh` runs it; the JVM case is #10297.
package LayoutSig

import Std.Core

record Handle[T] {
  value: T
}

union Wrap[T] {
  case One(v: T)
  case Empty
}

interface Shown {
  func label(self: in Self): String
}

impl[T] Shown for Handle[T] {
  func label(self: in Handle[T]): String = "h" + toString(self.value)
}

impl[T] Shown for Wrap[T] {
  func label(self: in Wrap[T]): String = match self { case One(v) -> "w" + toString(v); case Empty -> "-" }
}

record Holder {
  h: Handle[UInt]
}

func makeHandle(): Handle[UInt] = Handle(value = 3000000000u32)

func showHandle(h: in Handle[UInt]): String = h.label()

func makeWrap(): Wrap[UInt] = One(v = 4000000000u32)

func listOf(): Handle[ULong] {
  val x: Handle[ULong] = Handle(value = 18446744073709551615u64)
  x
}

func main(): Int {
  val h = makeHandle()
  println(showHandle(h))
  println(makeWrap().label())
  println(listOf().label())
  val hh = Holder(h = h)
  println(hh.h.label())
  0
}
