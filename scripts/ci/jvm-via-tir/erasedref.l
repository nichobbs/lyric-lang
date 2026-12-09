//! erasedref.l - a place of a primitive type passed to an `inout` parameter of a generic type (docs/70 phase 4b part 13, D1262): the
//! callee's parameter is the erased `Lyric$Ref$L`, so the reference the caller builds boxes what it reads and unboxes what it is given,
//! for a local, a record field and an array element.
package ErasedRefViaTirJvm

import Std.Core
import Std.Console

record Holder[T] {
  tag: Int

  func put(self: in Holder[T], x: inout T, v: in T): Unit {
    x = v
  }
}

record Slot {
  var n: Int
  var cells: array[2, Int]
}

func main(): Unit {
  val h: Holder[Int] = Holder(tag = 0)
  var z = 1
  h.put(z, 9)
  println(toString(z))
  val s = Slot(n = 2, cells = [3, 4])
  h.put(s.n, 20)
  println(toString(s.n))
  h.put(s.cells[1], 40)
  println(toString(s.cells[0] + s.cells[1]))
  val hl: Holder[Long] = Holder(tag = 0)
  var big = 5i64
  hl.put(big, 6000000000i64)
  println(toString(big))
}
