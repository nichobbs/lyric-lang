package LaySigLib

import Std.Core

pub interface Shown {
  func label(self: in Self): String
}

pub record Handle[T] {
  value: T
}

pub ref record Token[T] {
  value: T
}

pub union Wrap[T] {
  case One(v: T)
  case Empty
}

impl[T] Shown for Handle[T] {
  func label(self: in Handle[T]): String = "h" + toString(self.value)
}

impl[T] Shown for Token[T] {
  func label(self: in Token[T]): String = "t" + toString(self.value)
}

impl[T] Shown for Wrap[T] {
  func label(self: in Wrap[T]): String = match self { case One(v) -> "w" + toString(v); case Empty -> "-" }
}

pub func makeHandle(): Handle[UInt] = Handle(value = 7u32)

pub func showHandle(h: in Handle[UInt]): String = h.label()

pub func libUse(): String {
  val t: Token[UInt] = Token(value = 1u32)
  val e: Wrap[UInt] = Empty
  val h: Handle[UInt] = Handle(value = 2u32)
  val w: Wrap[UInt] = One(v = 3u32)
  t.label() + e.label() + h.label() + w.label()
}
