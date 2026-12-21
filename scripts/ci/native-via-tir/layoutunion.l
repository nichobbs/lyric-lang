package LayoutUnion

import Std.Core

interface Shown {
  func label(self: in Self): String
}

union Wrap[T] {
  case One(value: T)
  case Two(a: T, b: T)
  case Empty
}

impl[T] Shown for Wrap[T] {
  func label(self: in Wrap[T]): String = match self {
    case One(v) -> "<" + toString(v) + ">"
    case Two(a, b) -> "(" + toString(a) + " " + toString(b) + ")"
    case Empty -> "-"
  }
}

func viaIface(s: in Shown): String = s.label()

func main(): Int {
  val u: Wrap[UInt] = Two(a = 3000000000u32, b = 4000000000u32)
  println(u.label())
  println(viaIface(u))
  val m: Wrap[ULong] = One(value = 18446744073709551615u64)
  println(viaIface(m))
  val e: Wrap[UInt] = Empty
  println(viaIface(e))
  val i: Wrap[Int] = Two(a = 7, b = 8)
  println(viaIface(i))
  val v: Wrap[UInt] = Two(a = 3000000000u32, b = 4000000000u32)
  println(toString(u == v))
  println(toString(u == e))
  0
}
