//! Public-boundary and `inout` invariant re-checks (#7222).
@test_module
package Inv.BoundaryTests

import Std.Core
import Std.Collections
import Std.Testing
import Inv.Types
import Inv.Api

test "a valid value crosses every boundary" {
  var c = newCounter(3)
  assertEqualInt(readCount(c), 3, "in parameter")
  assertEqualInt(untouched(c), 3, "inout parameter left valid")
}

test "a public function taking a broken value panics before its body" {
  val c = newCounter(1)
  c.count = -1
  assertPanicsWith("in parameter", "InvariantViolated: Inv.Types.Counter", { -> val _ = readCount(c) })
}

test "a public function returning a broken value panics" {
  assertPanicsWith("result", "InvariantViolated: Inv.Types.Counter", { -> val _ = makeBroken() })
}

test "an inout parameter written to a broken value panics on exit" {
  var c = newCounter(1)
  assertPanicsWith("inout", "InvariantViolated: Inv.Types.Counter invariant count >= 0", { -> breakInPlace(c) })
}

test "an inout parameter of the declaring package's own type is re-checked on exit" {
  var c = newCounter(1)
  assertPanicsWith("local inout", "InvariantViolated: Inv.Types.Counter invariant count >= 0", { -> breakLocal(c) })
}

test "a generic invariant type crosses every boundary when valid" {
  val c = newCell(3, "a")
  assertEqualInt(readCell(c), 3, "generic in parameter")
}

test "a public function taking a broken generic value panics before its body" {
  val c = newCell(1, "a")
  c.n = -1
  assertPanicsWith("generic in parameter", "InvariantViolated: Inv.Types.Cell", { -> val _ = readCell(c) })
}

test "a public function returning a broken generic value panics" {
  assertPanicsWith("generic result", "InvariantViolated: Inv.Types.Cell", { -> val _ = makeBrokenCell() })
}

test "an inout generic parameter written to a broken value panics on exit" {
  var c = newCell(1, "a")
  assertPanicsWith("generic inout", "InvariantViolated: Inv.Types.Cell invariant n >= 0", { -> breakCell(c) })
}

func broken(): Counter {
  val c = newCounter(1)
  c.count = -1
  c
}

test "a valid value inside a container crosses the boundary" {
  val c = newCounter(2)
  assertEqualInt(readOption(Some(value = c)), 2, "Option")
  assertEqualInt(readOption(None), 0, "None")
  assertEqualInt(readResult(Ok(value = c)), 2, "Ok")
  assertEqualInt(readErr(Err(error = c)), 2, "Err")
  assertEqualInt(readPair((1, c)), 3, "tuple")
  assertEqualInt(readChain(Leaf(held = c)), 2, "union payload")
  assertEqualInt(readChain(Empty), 0, "payload-free case")
}

test "a broken value held in an Option panics" {
  val c = broken()
  assertPanicsWith("Option", "InvariantViolated: Inv.Types.Counter", { -> val _ = readOption(Some(value = c)) })
}

test "a broken value held in a Result panics on either side" {
  val c = broken()
  assertPanicsWith("Ok", "InvariantViolated: Inv.Types.Counter", { -> val _ = readResult(Ok(value = c)) })
  assertPanicsWith("Err", "InvariantViolated: Inv.Types.Counter", { -> val _ = readErr(Err(error = c)) })
}

test "a broken value held in a tuple panics" {
  val c = broken()
  assertPanicsWith("tuple", "InvariantViolated: Inv.Types.Counter", { -> val _ = readPair((1, c)) })
}

test "a broken value held in a union payload panics" {
  val c = broken()
  assertPanicsWith("union", "InvariantViolated: Inv.Types.Counter", { -> val _ = readChain(Leaf(held = c)) })
}

test "a returned container holding a broken value panics" {
  assertPanicsWith("Option result", "InvariantViolated: Inv.Types.Counter", { -> val _ = brokenOption() })
  assertPanicsWith("nested result", "InvariantViolated: Inv.Types.Counter", { -> val _ = brokenPair() })
}

test "an inout container whose value is broken panics on exit" {
  var c: Option[Counter] = Some(value = newCounter(1))
  assertPanicsWith("inout Option", "InvariantViolated: Inv.Types.Counter", { -> breakOption(c) })
}

test "a collection and a recursive union payload are not checked, by rule" {
  val c = broken()
  val cs: List[Counter] = newList()
  cs.add(c)
  assertEqualInt(readList(cs), 1, "List elements are not checked")
  assertEqualInt(readChain(More(next = Leaf(held = c))), -1, "a union's own type is not entered again")
}
