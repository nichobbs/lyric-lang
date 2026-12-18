package LayoutMember

import Std.Core
import Std.Collections

func show[A](x: in A): String = "<" + toString(x) + ">"

record Box[T] {
  value: T
  func label(self: in Box[T]): String = "<" + toString(self.value) + ">"
  func viaFree(self: in Box[T]): String = show(self.value)
  func viaMember(self: in Box[T]): String = "[" + self.label() + "]"
  func plain(self: in Box[T]): T = self.value
  func tagged(self: in Box[T], n: in Int): String = toString(self.value) + "/" + toString(n)
  func tagged(self: in Box[T]): String = "plain"
}

record Pair[A, B] {
  first: A
  second: B
  func both(self: in Pair[A, B]): String = toString(self.first) + "/" + toString(self.second)
}

func main(): Int {
  println(Box(value = 'x').label())
  println(Box(value = 7u32).label())
  println(Box(value = 3000000000u32).label())
  println(Box(value = 200u8).label())
  println(Box(value = 18446744073709551615u64).label())
  println(Box(value = "s").viaFree())
  println(Box(value = 3000000000u32).viaMember())
  println(toString(Box(value = 4).plain()))
  println(Box(value = 3000000000u32).tagged(5))
  println(Box(value = 3000000000u32).tagged())
  println(Pair(first = 'a', second = 9u8).both())
  0
}
