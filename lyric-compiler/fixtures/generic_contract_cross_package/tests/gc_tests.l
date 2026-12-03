//! A contract on another package's generic function holds in each specialisation (D928, #9484).
@test_module
package Gc.Tests

import Std.Core
import Std.Collections
import Std.Testing
import Std.Buffer
import Gc.Lib
import Gc.BufLib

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

test "an expression-bodied generic keeps its precondition" {
  assertEqualInt(keep(1, 9), 9, "satisfied")
  assertPanicsWith("expression body", "PreconditionViolated: Gc.Lib.keep requires n > 0", { -> val _ = keep(0, "x") })
}

test "a buffer result's length is checked in a consumer's specialisation (#9571)" {
  val b: buffer[Int] = sized(3, 7)
  assertEqualInt(b.length, 3, "length")
  assertPanicsWith(
    "ensures on a buffer result",
    "PostconditionViolated: Gc.BufLib.missized",
    { -> val _ = missized(2, 5) }
  )
}

test "a standard library generic keeps its contract in a consumer (#9571, the Std.* exemption is gone)" {
  val some: Option[Int] = Some(value = 3)
  assertEqualInt(unwrapOption(some), 3, "present")
  assertPanicsWith(
    "unwrapOption of None",
    "PreconditionViolated: Std.Core.unwrapOption requires isSome(o)",
    { -> val none: Option[Int] = None; val _ = unwrapOption(none) }
  )
  val items: slice[Int] = [4, 5, 6]
  val copy: buffer[Int] = fromSlice(items)
  assertEqualInt(copy.length, 3, "fromSlice")
}

test "a clause naming result and old(..) survives the contract metadata round trip" {
  assertEqualInt(bumped(4, "x"), 5, "satisfied")
  assertPanicsWith(
    "old and result in a restored generic",
    "PostconditionViolated: Gc.Lib.stalled",
    { -> val _ = stalled(4, "x") }
  )
}
