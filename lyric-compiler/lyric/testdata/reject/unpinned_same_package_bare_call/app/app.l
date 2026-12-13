package App

import Std.Core

record Box[T] {
  v: Option[T]
}

// The same for a call whose value is dropped: nothing fixes `T` of `emptyBox` (D1381).
func emptyBox[T](): Box[T] = Box(v = None)

func main(): Unit {
  emptyBox()
  println("done")
}
