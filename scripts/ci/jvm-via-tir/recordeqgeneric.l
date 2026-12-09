//! recordeqgeneric.l - `==` at a type parameter met at an instance of a generic record (docs/70 phase 4b part 14, D1264): `Tir.Mono` leaves the
//! built-in comparison for it, so no equality function is called or emitted (the code generator's equality function link answers only a plain
//! record class of the package, and an instance function `__lyric_eq_Box__Int_<n>` has none).
package Fixtures.RecordEqGenericViaTir

import Std.Core
import Std.Console as Console

record Box[T] {
  value: T
}

func same[T](a: T, b: T): Bool {
  a == b
}

func main(): Int {
  Console.println(toString(same(Box(value = 3), Box(value = 3))))
  Console.println(toString(same(Box(value = 3), Box(value = 4))))
  0
}
