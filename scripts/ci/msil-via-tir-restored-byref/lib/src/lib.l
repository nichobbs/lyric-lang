package ByrefLib

import Std.Core

pub record Box[T] {
  v: T

  func set(self: inout Box[T], v: in T): Unit {
    self = Box(v = v)
  }

  func fetch(self: in Box[T], x: inout T): Unit {
    x = self.v
  }

  func fetchOut(self: in Box[T], x: out T): Unit {
    x = self.v
  }
}

pub func Box.take[T](self: in Box[T], x: inout T): Unit {
  x = self.v
}

pub func Box.takeOut[T](self: in Box[T], x: out T): Unit {
  x = self.v
}
