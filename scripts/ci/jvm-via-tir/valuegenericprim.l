//! valuegenericprim.l - an instance of a generic function over a value-generic record whose array field is a `Long` array, lowered from TIR on
//! the JVM (docs/70 phase 4b part 21, D1397): reading the field of the instance asks for the package's `__lyricListToArr_J` helper while the
//! instance is lowered, so the helper is emitted after the functions only the typed IR has are lowered.
package Fixtures.ValueGenericPrimViaTir

import Std.Core
import Std.Console as Console

ref record FixedVec[T, N: Nat] {
  var data: array[N, T]
  var tag: String = "v"
}

func firstOf[T, N: Nat](v: in FixedVec[T, N]): T = v.data[0]

func main(): Unit {
  val names: array[2, String] = ["a", "b"]
  val fv = FixedVec(data = names)
  Console.println(firstOf(fv))
  val nums: array[3, Long] = [9i64, 8i64, 7i64]
  val fl = FixedVec(data = nums, tag = "n")
  Console.println(toString(firstOf(fl)))
  Console.println(fl.tag)
}
