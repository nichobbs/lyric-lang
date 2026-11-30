//! A contract on another package's generic function holds in each specialisation (D928, #9484).
@test_module
package Gc.Tests

import Std.Core
import Std.Collections
import Std.Testing
import Gc.Lib

test "a satisfied precondition returns the value" {
  assertEqual(firstPositive(1, "ok"), "ok", "string")
  assertEqualInt(firstPositive(2, 7), 7, "int")
  assertEqualInt(atIndex([10, 20, 30], 1), 20, "list element")
}

test "a violated precondition panics in the consumer's specialisation" {
  assertPanicsWith(
    "requires",
    "PreconditionViolated: Gc.Lib.firstPositive requires n > 0",
    { -> val _ = firstPositive(-1, "bad") }
  )
  assertPanicsWith(
    "requires on an int",
    "PreconditionViolated: Gc.Lib.firstPositive requires n > 0",
    { -> val _ = firstPositive(0, 5) }
  )
  assertPanicsWith("bounds", "PreconditionViolated: Gc.Lib.atIndex", { -> val _ = atIndex([1, 2], 2) })
}

test "a violated postcondition panics" {
  assertPanicsWith("ensures", "PostconditionViolated: Gc.Lib.padded ensures n > 0", { -> val _ = padded(-3, "x") })
}

test "an ensures clause on a generic holds in each instance" {
  assertEqualInt(echoed(4, true), 4, "int")
  assertPanicsWith(
    "ensures on an instance",
    "PostconditionViolated: Gc.Lib.echoed ensures ok",
    { -> val _ = echoed("s", false) }
  )
}

test "a precondition on a standard library generic is enforced in the consumer" {
  val some: Option[Int] = Some(value = 3)
  assertEqualInt(unwrapOption(some), 3, "present")
  assertPanicsWith(
    "unwrapOption of None",
    "PreconditionViolated: Std.Core.unwrapOption requires isSome(o)",
    { -> val none: Option[Int] = None; val _ = unwrapOption(none) }
  )
}
