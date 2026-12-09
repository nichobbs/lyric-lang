//! recordeqgeneric.l - `==` at a type parameter met at an instance of a generic record (docs/70 phase 4b part 14, D1264): `Tir.Mono` calls the
//! instance's own equality function (`__lyric_eq_Box__Int_<n>`), for which the code generator has no class (one `Box` class serves every
//! instance), so the caller stays on the AST path and the program prints what that path's does.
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
