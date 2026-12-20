//! elided_unused_member.l - a body-less member of a generic record that no instance calls (docs/70 phase 4c, D1520, D1516): `Tir.Mono` keeps no
//! erased body for it, so it is emitted as the throwing stub of an elided member and the program still builds, verifies and runs.
package ElidedUnusedMemberViaTirMsil

import Std.Core
import Std.Console as Console

record Box[T] {
  value: T
  func label(self: in Box[T]): String = "<" + toString(self.value) + ">"
  func neverCalled(self: in Box[T]): T = self.value
  func neverCalledEither(self: in Box[T], n: in Int): String = toString(self.value) + "/" + toString(n)
}

func main(): Int {
  Console.println(Box(value = 7).label())
  0
}
