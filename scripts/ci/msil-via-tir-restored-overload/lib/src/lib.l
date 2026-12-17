package OverLib

import Std.Core

pub record Pack[T] {
  value: T

  func combine(self: in Pack[T]): T {
    self.value
  }

  func combine(self: in Pack[T], v: T): T {
    v
  }
}

pub func pack[T](v: in T): Pack[T] {
  Pack(value = v)
}
