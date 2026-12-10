//! longindexslice.l - an element of an array with a `Long` index passed `inout`, and `==` on slices, lowered from TIR on the JVM (docs/70 phase 4b
//! part 16, D1323): the index is narrowed with the same bounds check as a read, and two slices compare by identity.
package Fixtures.LongIndexSliceViaTir

import Std.Core
import Std.Console as Console

func setTo(x: inout Int, v: in Int): Unit {
  x = v
}

func throughLongIndex(): Int {
  var a: array[3, Int] = [1, 2, 3]
  val i: Long = 2
  setTo(a[i], 11)
  a[2]
}

func sameSlice(): Bool {
  val a = [1, 2].toSlice()
  val b = a
  a == b
}

func otherSlice(): Bool {
  val a = [1, 2].toSlice()
  val b = [1, 2].toSlice()
  a != b
}

func main(): Unit {
  Console.println("index=" + toString(throughLongIndex()))
  Console.println("same=" + toString(sameSlice()))
  Console.println("other=" + toString(otherSlice()))
}
