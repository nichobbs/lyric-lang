//! union_impl_calls.l - a generic union's `impl` member called directly at a closed, non-instance argument and from inside its own
//! erased body (a recursive call on `Tree[T]`), lowered from TIR on dotnet (#10267).  `msil-via-tir-e2e.sh` runs it.
package UnionImplCallsViaTirMsil

import Std.Core

interface Labeled {
  func label(self: in Self): String
}

union Wrap[T] {
  case W(v: T)
}

impl[T] Labeled for Wrap[T] {
  func label(self: in Wrap[T]): String = match self { case W(v) -> "wrap:" + toString(v) }
}

union Tree[T] {
  case Leaf(v: T)
  case Node(left: Tree[T], right: Tree[T])
}

impl[T] Labeled for Tree[T] {
  func label(self: in Tree[T]): String = match self { case Leaf(v) -> toString(v); case Node(l, r) -> "(" + l.label() + " " + r.label() + ")" }
}

func main(): Int {
  val w: Wrap[Int] = W(v = 5)
  println(w.label())
  val t: Tree[Int] = Node(left = Leaf(v = 1), right = Node(left = Leaf(v = 2), right = Leaf(v = 3)))
  println(t.label())
  0
}
