package App

import Std.Core

// Nothing fixes `T` of `noneOf`, a generic of this package: the argument `None` carries no type and the
// result is a Bool.  It is T0224 as for an imported generic (D1380), not an internal compiler error.
// Writing `noneOf[Int](None)` is accepted.
func noneOf[T](a: in Option[T]): Bool = match a { case Some(_) -> false; case None -> true }

func main(): Unit {
  val empty = noneOf(None)
  println(toString(empty))
}
