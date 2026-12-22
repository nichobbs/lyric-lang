package LayoutRecords

import Std.Core

interface Shown {
  func label(self: in Self): String
}

record Box[T] {
  value: T
  tag: String
  count: Int
}

record Pair[A, B] {
  first: A
  second: B
}

record Wrap[T] {
  inner: Box[T]
  extra: T
}

impl[T] Shown for Box[T] {
  func label(self: in Box[T]): String = self.tag + ":" + toString(self.value) + "x" + toString(self.count)
}

impl[A, B] Shown for Pair[A, B] {
  func label(self: in Pair[A, B]): String = toString(self.first) + "/" + toString(self.second)
}

impl[T] Shown for Wrap[T] {
  func label(self: in Wrap[T]): String = "[" + self.inner.label() + "|" + toString(self.extra) + "]"
}

func viaIface(s: in Shown): String = s.label()

func main(): Int {
  val b = Box(value = 3000000000u32, tag = "u", count = 2)
  val p = Pair(first = 18446744073709551615u64, second = 200u8)
  val w = Wrap(inner = Box(value = 4000000000u32, tag = "w", count = 3), extra = 3000000001u32)
  println(viaIface(b))
  println(viaIface(p))
  println(viaIface(w))
  println(b.label())
  println(w.label())
  println(viaIface(Box(value = 7, tag = "i", count = 1)))
  println(toString(b == Box(value = 3000000000u32, tag = "u", count = 2)))
  println(toString(b == Box(value = 3000000001u32, tag = "u", count = 2)))
  0
}
