//! `where` bounds on a record's or `impl`'s own type parameters are usable in method bodies at run time (#10698,
//! D1706). Run on dotnet, the JVM and native.
@test_module
package Lyric.OwnerBoundsSelfTest

import Std.Core
import Std.Testing

interface Named {
  func name(self: in Self): String
}

record Dog {
  n: String
}

impl Named for Dog {
  func name(self: in Dog): String {
    self.n
  }
}

record Box[T] {
  v: T
}

interface Shows {
  func show(self: in Self): String
}

impl[T] Shows for Box[T]
  where T: Named
{
  func show(self: in Box[T]): String {
    self.v.name()
  }
}

record Holder[T]
  where T: Named
{
  v: T

  func label(self: in Holder[T]): String {
    self.v.name()
  }
}

func showAll(s: in Shows): String {
  s.show()
}

test "a bounded impl method calls its bound, directly and through the interface" {
  assertEqual(Box(v = Dog(n = "rex")).show(), "rex", "direct")
  assertEqual(showAll(Box(v = Dog(n = "fido"))), "fido", "through the interface")
}

test "a record method calls its record's bound" {
  assertEqual(Holder(v = Dog(n = "bo")).label(), "bo", "record bound")
}
