package App

import Std.Core

// A generic of this package whose type argument nothing fixes (`None` carries no type, the result is a Bool).  The checker
// should report T0224, as it does for an imported generic (case unpinned_type_argument); today it reports I0002.  Either way
// the call is rejected before the AST monomorphiser could say M0002, so M0002 is not reachable, and the typed IR never sees it.
func noneOf[T](a: in Option[T]): Bool {
  isNone(a)
}

func main(): Unit {
  println(toString(noneOf(None)))
}
