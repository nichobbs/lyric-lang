//! distinct_compound_jvm_self_test.l — JVM coverage of `op=` on a distinct type over `String` and over another
//! distinct type (#10580, D1691).
//!
//! Run in CI via `lyric test --target jvm` (`scripts/ci/jvm-generics-self-tests-batch.sh`).  JVM only until the
//! MSIL lowering accepts these two forms (#10610).  Imports only `Std.*`.
@test_module
package Jvm.DistinctCompoundJvmSelfTest

import Std.Testing

type Cents = Long derives Add

type Wrapped = Cents derives Add

type Name = String derives Add

test "+= on a distinct type over a distinct type" {
  var total = Wrapped.from(Cents.from(2i64))
  total += Wrapped.from(Cents.from(3i64))
  assertTrue(total == Wrapped.from(Cents.from(5i64)), "nested compound")
}

test "+= on a distinct String" {
  var name = Name.from("a")
  name += Name.from("b")
  assertTrue(name == Name.from("ab"), "String compound")
}
