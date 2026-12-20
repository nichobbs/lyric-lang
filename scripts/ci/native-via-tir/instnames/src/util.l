//! util.l - the generic function both `Msg` types go through.
package Util

pub record Held[T] {
  value: T
  count: Int
}

pub func hold[T](x: in T, n: in Int): Held[T] {
  Held(value = x, count = n)
}

pub func countOf[T](h: in Held[T]): Int {
  h.count
}
