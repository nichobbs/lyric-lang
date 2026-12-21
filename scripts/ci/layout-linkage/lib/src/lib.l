package LayLinkLib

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

pub union Wrap[T] {
  case One(value: T)
  case Empty
}

impl[T] Shown for Wrap[T] {
  func label(self: in Wrap[T]): String = match self {
    case One(v) -> "(" + toString(v) + ")"
    case Empty -> "-"
  }
}

pub func describe(x: in UInt): String = Box(value = x).label()

pub func shownOf(x: in ULong): Shown = Box(value = x)

pub func wrapped(x: in UInt): Shown = One(value = x)
