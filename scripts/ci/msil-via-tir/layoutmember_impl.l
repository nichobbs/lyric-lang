//! layoutmember_impl.l - an `impl` member of a generic record that renders its type parameter (docs/70 phase 4c, D1520, D1516): `Tir.Mono` leaves
//! it without an erased body and every call is an instance at closed arguments, so the member's header carries the throwing stub and not an empty
//! body; `msil-via-tir-e2e.sh` runs it and `ilverify-selfhosted.sh` verifies the emitted method.
package LayoutMemberImpl

import Std.Core

interface Shown {
  func label(self: in Self): String
}

record Box[T] {
  value: T
}

impl[T] Shown for Box[T] {
  func label(self: in Box[T]): String = "<" + toString(self.value) + ">"
}

func main(): Int {
  println(Box(value = 'x').label())
  println(Box(value = 3000000000u32).label())
  println(Box(value = 18446744073709551615u64).label())
  println(Box(value = 4).label())
  0
}
