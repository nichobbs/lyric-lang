package OpaqueImpl

import Std.Core

pub interface Named {
  func name(self: in Named): String
}

pub opaque type Hidden {
  label: String
}

func labelOf(h: in Hidden): String {
  h.label
}

impl Named for Hidden {
  func name(self: in Hidden): String {
    labelOf(self)
  }
}

func viaIface(n: in Named): String = n.name()

func main(): Int {
  val h = Hidden(label = "x")
  println(h.name())
  println(viaIface(h))
  0
}
