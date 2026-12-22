//! elided_unused_member.l - members of a generic record that no instance calls (docs/70 phase 4c, D1555): each keeps its erased body, lowered from the
//! typed IR like any member, so the program builds, verifies and runs.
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
