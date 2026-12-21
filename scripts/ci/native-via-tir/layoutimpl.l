package LayoutImpl

import Std.Core

interface Shown {
  func label(self: in Self): String
}

record Box[T] {
  value: T
}

impl[T] Shown for Box[T] {
  func label(self: in Box[T]): String = "<" + toString(self.value) + ">"
}

func viaIface(s: in Shown): String = s.label()

func main(): Int {
  val b = Box(value = 3000000000u32)
  println(b.label())
  println(viaIface(b))
  println(Box(value = 18446744073709551615u64).label())
  println(Box(value = 7).label())
  println(viaIface(Box(value = 7)))
  0
}
