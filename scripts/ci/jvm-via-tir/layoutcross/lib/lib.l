package Lay.Lib

import Std.Core

pub interface Shown {
  func label(self: in Self): String
}

pub record Box[T] {
  value: T
}

impl[T] Shown for Box[T] {
  func label(self: in Box[T]): String = "<" + toString(self.value) + ">"
}

pub func describe(x: in UInt): String = Box(value = x).label()

pub func shownOf(x: in ULong): Shown = Box(value = x)
