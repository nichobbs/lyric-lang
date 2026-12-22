//! layoutrefrecord.l - a `ref record` at a layout-divergent argument has identity equality: the class of its instance carries no
//! structural `Equals` (#10261), while a value record at the same argument does.  `msil-via-tir-e2e.sh` runs it (and `jvm-via-tir-e2e.sh` runs its copy in `scripts/ci/jvm-via-tir/`).
package LayoutRefRecord

import Std.Core
import Std.Collections

interface Shown {
  func label(self: in Self): String
}

ref record Handle[T] {
  value: T
}

record Pair[T] {
  value: T
}

impl[T] Shown for Handle[T] {
  func label(self: in Handle[T]): String = "h" + toString(self.value)
}

impl[T] Shown for Pair[T] {
  func label(self: in Pair[T]): String = "p" + toString(self.value)
}

func main(): Int {
  val a = Handle(value = 3000000000u32)
  val b = Handle(value = 3000000000u32)
  val hs: List[Handle[UInt]] = newList()
  hs.add(a)
  println(toString(hs.contains(b)))
  println(toString(hs.contains(a)))
  val p = Pair(value = 3000000000u32)
  val q = Pair(value = 3000000000u32)
  val ps: List[Pair[UInt]] = newList()
  ps.add(p)
  println(toString(ps.contains(q)))
  println(a.label() + " " + p.label())
  0
}
