package SLib

import Std.Core

// Generic functions over slice[T] that a restored dependency carries to its consumer: the consumer instantiates them at Byte, where a slice is a
// byte[] on the JVM.
pub func echoSlice[T](xs: in slice[T]): slice[T] = xs

pub func firstOf[T](xs: in slice[T], d: in T): T {
  if xs.length == 0 {
    d
  } else {
    xs[0]
  }
}

pub func growSlice[T](xs: in slice[T], x: in T): slice[T] = xs.append(x)

pub record Cells[T] {
  items: slice[T]
}

pub func cellCount[T](c: in Cells[T]): Int = c.items.length

pub func cellsOf[T](xs: in slice[T]): Cells[T] = Cells(items = xs)

pub func cellItems[T](c: in Cells[T]): slice[T] = c.items
