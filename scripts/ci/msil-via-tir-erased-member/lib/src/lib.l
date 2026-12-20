package ErasedLib

import Std.Core

pub ref record Box[T] {
  var v: T

  func mapTo[U](self: in Box[T], f: (T) -> U): Box[U] {
    Box(v = f(self.v))
  }

  func pairWith[U](self: in Box[T], other: in U): String {
    toString(self.v) + "/" + toString(other)
  }
}

pub func box[T](x: in T): Box[T] = Box(v = x)
