package App

import Std.Core

record Bag[T] {
  items: slice[T]
}

// `T` of `newBag` is in its result, but nothing ever fixes it: the binding is never used, so no later use can say
// what `T` is.  M0002 from the monomorphiser (D1381), not an internal compiler error.
func newBag[T](): Bag[T] = Bag(items = [])

func main(): Unit {
  val b = newBag()
  println("done")
}
